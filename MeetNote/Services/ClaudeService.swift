import Foundation

final class ClaudeService: NotesService {
    private let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    private let apiVersion = "2023-06-01"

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
        guard !apiKey.isEmpty else { throw NotesError.missingAPIKey(provider: "Anthropic") }

        let prompt = buildNotesPrompt(transcript: transcript, meetingTitle: meetingTitle, hasImages: !images.isEmpty)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Claude content blocks: text block + optional image blocks (base64
        // JPEG). `imageDetail` is OpenAI-specific; Claude doesn't expose a
        // detail knob, so we ignore it here.
        let content: Any
        if images.isEmpty {
            content = prompt
        } else {
            var blocks: [[String: Any]] = [["type": "text", "text": prompt]]
            for data in images {
                blocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/jpeg",
                        "data": data.base64EncodedString()
                    ]
                ])
            }
            content = blocks
        }

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 4096,
            "messages": [
                ["role": "user", "content": content]
            ]
        ]

        let httpBody = try JSONSerialization.data(withJSONObject: body)
        request.httpBody = httpBody

        let started = AppLogger.shared.logRequest(
            tag: "Claude",
            method: "POST",
            url: endpoint,
            bodySize: httpBody.count,
            extra: "model=\(model) images=\(images.count)"
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            AppLogger.shared.logResponseError(tag: "Claude", started: started, error: error)
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            AppLogger.shared.logResponse(tag: "Claude", started: started, status: -1, bodySize: data.count, message: "non-HTTP response")
            throw NotesError.invalidResponse
        }

        if http.statusCode != 200 {
            let rawBody = String(data: data, encoding: .utf8) ?? "unknown"
            let friendly = Self.extractErrorMessage(from: data) ?? rawBody
            AppLogger.shared.logResponse(tag: "Claude", started: started, status: http.statusCode, bodySize: data.count, message: friendly)
            throw NotesError.apiError(http.statusCode, friendly)
        }

        AppLogger.shared.logResponse(tag: "Claude", started: started, status: http.statusCode, bodySize: data.count)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else {
            throw NotesError.invalidResponse
        }

        // Claude may return multiple content blocks (e.g. thinking + text
        // in extended-thinking mode). Collect every `text` block so we don't
        // drop output or fail if the first block happens to be non-text.
        let texts = content.compactMap { block -> String? in
            guard block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }
        let combined = texts.joined(separator: "\n\n")
        guard !combined.isEmpty else { throw NotesError.invalidResponse }

        if let stopReason = json["stop_reason"] as? String, stopReason == "max_tokens" {
            AppLogger.shared.warn("Output truncated at max_tokens. Meeting notes may be incomplete.", tag: "Claude")
        }

        return combined
    }

    /// Anthropic error envelope: `{"type": "error", "error": {"type": "...", "message": "..."}}`
    private static func extractErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String else {
            return nil
        }
        return message
    }
}
