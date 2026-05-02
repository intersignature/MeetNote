import Foundation
import AVFoundation

enum WhisperError: LocalizedError {
    case missingAPIKey
    case invalidResponse
    case apiError(Int, String)
    case chunkingFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "OpenAI API key is missing. Add it in Settings."
        case .invalidResponse: return "Invalid response from Whisper API."
        case .apiError(let code, let msg): return "Whisper API error (\(code)): \(msg)"
        case .chunkingFailed(let msg): return "Failed to split audio: \(msg)"
        }
    }
}

final class WhisperService {
    private let endpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions")!
    private let chunkSizeLimit: Int64 = 24 * 1024 * 1024   // 24 MB (Whisper limit is 25)
    private let chunkDuration: TimeInterval = 600          // 10 min chunks
    private let maxAttempts = 3

    // Whisper `prompt` biases the model toward expected language and vocabulary.
    // It should be written in the language of the audio, so we pick per language
    // to avoid pushing e.g. English meetings toward Thai output. Kept under
    // ~200 chars to stay well below Whisper's 224-token limit. Technical terms
    // stay in English so the model transcribes them as-is.
    private static let prompts: [String: String] = [
        "th": """
        บันทึกการประชุมทีมพัฒนา software พูดคุยเกี่ยวกับ Swift, Kotlin, \
        React Native, Flutter, SwiftUI, UI/UX, API, backend, sprint, \
        deployment, code review, และ bug fix
        """,
        "en": """
        Software engineering meeting notes. Topics include Swift, Kotlin, \
        React Native, Flutter, SwiftUI, UI/UX, API, backend, sprint, \
        deployment, code review, and bug fix.
        """
    ]

    private static func contextPrompt(for language: String) -> String? {
        prompts[language]
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 1200     // 20 min per upload
        config.timeoutIntervalForResource = 3600    // 1 hr total per chunk
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    func transcribe(
        audioURL: URL,
        apiKey: String,
        model: String,
        language: String = "auto",
        onProgress: ((_ chunk: Int, _ total: Int) -> Void)? = nil
    ) async throws -> String {
        guard !apiKey.isEmpty else { throw WhisperError.missingAPIKey }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: audioURL.path)[.size] as? Int64) ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)

        if fileSize <= chunkSizeLimit {
            AppLogger.shared.info("transcribe \(audioURL.lastPathComponent) (\(sizeStr)) — single shot", tag: "Whisper")
            onProgress?(1, 1)
            let started = Date()
            let text = try await transcribeWithRetry(audioURL: audioURL, apiKey: apiKey, model: model, language: language)
            let dur = String(format: "%.2fs", Date().timeIntervalSince(started))
            AppLogger.shared.info("transcribe \(audioURL.lastPathComponent) done — chars=\(text.count) in \(dur)", tag: "Whisper")
            return text
        } else {
            AppLogger.shared.info("transcribe \(audioURL.lastPathComponent) (\(sizeStr)) — needs chunking (>\(ByteCountFormatter.string(fromByteCount: chunkSizeLimit, countStyle: .file)))", tag: "Whisper")
            let started = Date()
            let text = try await transcribeChunked(audioURL: audioURL, apiKey: apiKey, model: model, language: language, onProgress: onProgress)
            let dur = String(format: "%.2fs", Date().timeIntervalSince(started))
            AppLogger.shared.info("transcribe \(audioURL.lastPathComponent) done — chars=\(text.count) in \(dur)", tag: "Whisper")
            return text
        }
    }

    // MARK: - Retry wrapper

    private func transcribeWithRetry(audioURL: URL, apiKey: String, model: String, language: String) async throws -> String {
        var lastError: Error = WhisperError.invalidResponse
        for attempt in 1...maxAttempts {
            do {
                return try await transcribeSingle(audioURL: audioURL, apiKey: apiKey, model: model, language: language)
            } catch {
                lastError = error
                guard attempt < maxAttempts, Self.isRetryable(error) else { throw error }
                let backoff = UInt64(pow(2.0, Double(attempt))) * 1_000_000_000  // 2s, 4s
                AppLogger.shared.warn("attempt \(attempt) failed: \(error.localizedDescription). Retrying in \(backoff / 1_000_000_000)s…", tag: "Whisper")
                try await Task.sleep(nanoseconds: backoff)
            }
        }
        throw lastError
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .notConnectedToInternet,
                 .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost,
                 .resourceUnavailable, .httpTooManyRedirects:
                return true
            default:
                return false
            }
        }
        if case WhisperError.apiError(let code, _) = error {
            return code >= 500 || code == 429
        }
        return false
    }

    // MARK: - Single File

    private func transcribeSingle(audioURL: URL, apiKey: String, model: String, language: String) async throws -> String {
        let boundary = UUID().uuidString
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let audioData = try Data(contentsOf: audioURL)
        let fileName = audioURL.lastPathComponent

        var body = Data()

        func append(_ string: String) { body.append(string.data(using: .utf8)!) }

        // Model
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        append("\(model)\r\n")

        // Response format — `json` works for whisper-1 and gpt-4o-transcribe*.
        // We parse the `text` field below to keep one codepath.
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"response_format\"\r\n\r\n")
        append("json\r\n")

        // Language hint — skip when "auto" so Whisper detects automatically.
        if language != "auto", !language.isEmpty {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
            append("\(language)\r\n")
        }

        // Context prompt — picked per language so we don't push an English
        // meeting toward Thai output (or vice versa). Skipped for unknown
        // languages / auto-detect to avoid biasing detection.
        if let prompt = Self.contextPrompt(for: language) {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"prompt\"\r\n\r\n")
            append("\(prompt)\r\n")
        }

        // File
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n")
        append("Content-Type: audio/mp4\r\n\r\n")
        body.append(audioData)
        append("\r\n")
        append("--\(boundary)--\r\n")

        request.httpBody = body

        let started = AppLogger.shared.logRequest(
            tag: "Whisper",
            method: "POST",
            url: endpoint,
            bodySize: body.count,
            extra: "model=\(model) file=\(fileName) lang=\(language)"
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            AppLogger.shared.logResponseError(tag: "Whisper", started: started, error: error)
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            AppLogger.shared.logResponse(tag: "Whisper", started: started, status: -1, bodySize: data.count, message: "non-HTTP response")
            throw WhisperError.invalidResponse
        }

        if http.statusCode != 200 {
            let msg = String(data: data, encoding: .utf8) ?? "unknown"
            AppLogger.shared.logResponse(tag: "Whisper", started: started, status: http.statusCode, bodySize: data.count, message: msg)
            throw WhisperError.apiError(http.statusCode, msg)
        }

        AppLogger.shared.logResponse(tag: "Whisper", started: started, status: http.statusCode, bodySize: data.count)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw WhisperError.invalidResponse
        }
        return text
    }

    // MARK: - Chunked Transcription

    private func transcribeChunked(
        audioURL: URL,
        apiKey: String,
        model: String,
        language: String,
        onProgress: ((Int, Int) -> Void)?
    ) async throws -> String {
        let chunks = try await splitAudio(audioURL: audioURL)
        // Remove the chunks + their parent dir. If we only remove the files,
        // the empty `chunks-<track>/` dir prevents the meeting dir from being
        // cleaned at the end of processInBackground.
        defer {
            for chunk in chunks { try? FileManager.default.removeItem(at: chunk) }
            if let parent = chunks.first?.deletingLastPathComponent() {
                try? FileManager.default.removeItem(at: parent)
            }
        }

        AppLogger.shared.info("Splitting \(audioURL.lastPathComponent) into \(chunks.count) chunk(s)", tag: "Whisper")
        var parts: [String] = []
        for (index, chunk) in chunks.enumerated() {
            onProgress?(index + 1, chunks.count)
            let text = try await transcribeWithRetry(audioURL: chunk, apiKey: apiKey, model: model, language: language)
            parts.append(text)
            AppLogger.shared.info("Transcribed chunk \(index + 1)/\(chunks.count)", tag: "Whisper")
        }

        return parts.joined(separator: "\n\n")
    }

    private func splitAudio(audioURL: URL) async throws -> [URL] {
        let asset = AVURLAsset(url: audioURL)
        let duration = try await asset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(duration)

        let chunkCount = Int(ceil(totalSeconds / chunkDuration))
        // Per-source subdir so parallel mic + system chunking doesn't collide
        // when both tracks exceed the 24MB threshold.
        let sourceName = audioURL.deletingPathExtension().lastPathComponent
        let outputDir = audioURL.deletingLastPathComponent()
            .appendingPathComponent("chunks-\(sourceName)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        var urls: [URL] = []

        for i in 0..<chunkCount {
            let startTime = CMTime(seconds: Double(i) * chunkDuration, preferredTimescale: 600)
            let chunkLen = min(chunkDuration, totalSeconds - Double(i) * chunkDuration)
            let timeRange = CMTimeRange(
                start: startTime,
                duration: CMTime(seconds: chunkLen, preferredTimescale: 600)
            )

            let chunkURL = outputDir.appendingPathComponent("chunk_\(i).m4a")
            try? FileManager.default.removeItem(at: chunkURL)

            guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                throw WhisperError.chunkingFailed("Could not create export session")
            }

            export.outputURL = chunkURL
            export.outputFileType = .m4a
            export.timeRange = timeRange

            await export.export()

            if let error = export.error {
                throw WhisperError.chunkingFailed(error.localizedDescription)
            }

            urls.append(chunkURL)
        }

        return urls
    }
}
