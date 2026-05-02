import Foundation

final class OpenAINotesService: NotesService {
    private let chatEndpoint = URL(string: "https://api.openai.com/v1/chat/completions")!
    private let responsesEndpoint = URL(string: "https://api.openai.com/v1/responses")!

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 1200     // 20 min per request
        config.timeoutIntervalForResource = 3600    // 1 hr total
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    func generateNotes(
        transcript: String,
        meetingTitle: String,
        apiKey: String,
        model: String,
        images: [Data],
        imageDetail: String
    ) async throws -> String {
        guard !apiKey.isEmpty else { throw NotesError.missingAPIKey(provider: "OpenAI") }

        // GPT-5 family ships on the newer Responses API; earlier chat models
        // stay on /v1/chat/completions. Schema + response parsing differ.
        let useResponsesAPI = model.hasPrefix("gpt-5")

        // Only the gpt-4o family accepts images on chat completions. GPT-5
        // Responses API also accepts images but via a different schema; to
        // keep the path simple we drop images for gpt-5 and log once.
        let supportsVision = !images.isEmpty && !useResponsesAPI && model.contains("gpt-4o")
        if !images.isEmpty && !supportsVision {
            AppLogger.shared.warn("\(images.count) frame(s) dropped — model \(model) does not support vision input here", tag: "OpenAINotes")
        }

        let prompt = buildNotesPrompt(transcript: transcript, meetingTitle: meetingTitle, hasImages: supportsVision)

        var request = URLRequest(url: useResponsesAPI ? responsesEndpoint : chatEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any]
        if useResponsesAPI {
            body = ["model": model, "input": prompt]
        } else if supportsVision {
            var content: [[String: Any]] = [["type": "text", "text": prompt]]
            for data in images {
                content.append([
                    "type": "image_url",
                    "image_url": [
                        "url": "data:image/jpeg;base64,\(data.base64EncodedString())",
                        "detail": imageDetail
                    ]
                ])
            }
            body = ["model": model, "messages": [["role": "user", "content": content]]]
        } else {
            body = ["model": model, "messages": [["role": "user", "content": prompt]]]
        }

        let httpBody = try JSONSerialization.data(withJSONObject: body)
        request.httpBody = httpBody

        let started = AppLogger.shared.logRequest(
            tag: "OpenAINotes",
            method: "POST",
            url: request.url,
            bodySize: httpBody.count,
            extra: "model=\(model) images=\(supportsVision ? images.count : 0)"
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            AppLogger.shared.logResponseError(tag: "OpenAINotes", started: started, error: error)
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            AppLogger.shared.logResponse(tag: "OpenAINotes", started: started, status: -1, bodySize: data.count, message: "non-HTTP response")
            throw NotesError.invalidResponse
        }

        if http.statusCode != 200 {
            let rawBody = String(data: data, encoding: .utf8) ?? "unknown"
            let friendly = Self.extractErrorMessage(from: data) ?? rawBody
            AppLogger.shared.logResponse(tag: "OpenAINotes", started: started, status: http.statusCode, bodySize: data.count, message: friendly)
            if http.statusCode == 404 && model.hasPrefix("gpt-5") {
                throw NotesError.apiError(
                    http.statusCode,
                    "\(friendly)\n\nGPT-5 requires organization verification at platform.openai.com → Settings → Organization. Tier 1+ accounts only."
                )
            }
            throw NotesError.apiError(http.statusCode, friendly)
        }

        AppLogger.shared.logResponse(tag: "OpenAINotes", started: started, status: http.statusCode, bodySize: data.count)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NotesError.invalidResponse
        }

        if useResponsesAPI {
            return try parseResponsesAPI(json)
        } else {
            return try parseChatCompletions(json)
        }
    }

    private func parseChatCompletions(_ json: [String: Any]) throws -> String {
        guard let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw NotesError.invalidResponse
        }
        return content
    }

    /// Responses API: prefer the convenience `output_text`, else walk
    /// `output[].content[].text` for the first `output_text` chunk.
    private func parseResponsesAPI(_ json: [String: Any]) throws -> String {
        if let text = json["output_text"] as? String, !text.isEmpty {
            return text
        }
        if let output = json["output"] as? [[String: Any]] {
            for item in output {
                guard let content = item["content"] as? [[String: Any]] else { continue }
                for block in content {
                    if let text = block["text"] as? String, !text.isEmpty {
                        return text
                    }
                }
            }
        }
        throw NotesError.invalidResponse
    }

    /// OpenAI error envelope: `{"error": {"message": "...", "type": "...", "code": "..."}}`
    private static func extractErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String else {
            return nil
        }
        return message
    }
}
