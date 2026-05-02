import Foundation

enum NotionError: LocalizedError {
    case notConfigured
    case apiError(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Notion API key or Database ID is not configured."
        case .apiError(let msg): return "Notion API error: \(msg)"
        }
    }
}

final class NotionService {
    private let apiVersion = "2022-06-28"
    private let baseURL = URL(string: "https://api.notion.com/v1")!

    func save(meeting: Meeting, apiKey: String, databaseID: String) async throws -> URL {
        guard !apiKey.isEmpty, !databaseID.isEmpty else {
            throw NotionError.notConfigured
        }

        let allBlocks = buildBlocks(meeting: meeting)
        let firstBatch = Array(allBlocks.prefix(100))
        let overflow = Array(allBlocks.dropFirst(100))

        let body: [String: Any] = [
            "parent": ["database_id": databaseID],
            "properties": [
                "title": ["title": [["text": ["content": meeting.title]]]]
            ],
            "children": firstBatch
        ]

        let response = try await request(
            path: "pages",
            method: "POST",
            payload: body,
            apiKey: apiKey
        )

        guard let pageID = response["id"] as? String,
              let urlString = response["url"] as? String,
              let pageURL = URL(string: urlString) else {
            throw NotionError.apiError("Unexpected response format")
        }

        if !overflow.isEmpty {
            try await appendBlocks(overflow, to: pageID, apiKey: apiKey)
        }

        return pageURL
    }

    private func appendBlocks(_ blocks: [[String: Any]], to blockID: String, apiKey: String) async throws {
        var offset = 0
        while offset < blocks.count {
            let chunk = Array(blocks[offset..<min(offset + 100, blocks.count)])
            _ = try await request(
                path: "blocks/\(blockID)/children",
                method: "PATCH",
                payload: ["children": chunk],
                apiKey: apiKey
            )
            offset += 100
        }
    }

    @discardableResult
    private func request(
        path: String,
        method: String,
        payload: [String: Any],
        apiKey: String
    ) async throws -> [String: Any] {
        let url = baseURL.appendingPathComponent(path)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiVersion, forHTTPHeaderField: "Notion-Version")
        let httpBody = try JSONSerialization.data(withJSONObject: payload)
        req.httpBody = httpBody

        let started = AppLogger.shared.logRequest(
            tag: "Notion",
            method: method,
            url: url,
            bodySize: httpBody.count
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            AppLogger.shared.logResponseError(tag: "Notion", started: started, error: error)
            throw error
        }

        if let http = response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) {
                let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
                    ?? "HTTP \(http.statusCode)"
                AppLogger.shared.logResponse(tag: "Notion", started: started, status: http.statusCode, bodySize: data.count, message: msg)
                throw NotionError.apiError(msg)
            }
            AppLogger.shared.logResponse(tag: "Notion", started: started, status: http.statusCode, bodySize: data.count)
        }

        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: - Block building

    private func buildBlocks(meeting: Meeting) -> [[String: Any]] {
        var blocks: [[String: Any]] = []

        blocks.append(paragraph("📅 \(meeting.displayDate) · \(meeting.formattedDuration)"))
        if let url = meeting.sourceURL {
            blocks.append(paragraph("🔗 \(url)"))
        }
        blocks.append(divider())

        if let notes = meeting.notes, !notes.isEmpty {
            blocks.append(contentsOf: markdownToBlocks(notes))
        }

        if let transcript = meeting.transcript, !transcript.isEmpty {
            blocks.append(divider())
            let lines = transcript.components(separatedBy: "\n")
            // Keep well under the 100-child toggle limit
            let cap = 90
            var children: [[String: Any]] = lines.prefix(cap).map {
                paragraph($0.isEmpty ? " " : $0)
            }
            if lines.count > cap {
                children.append(paragraph("… (\(lines.count - cap) more lines — see Obsidian for full transcript)"))
            }
            blocks.append(toggle("Full Transcript", children: children))
        }

        return blocks
    }

    private func markdownToBlocks(_ markdown: String) -> [[String: Any]] {
        var blocks: [[String: Any]] = []
        for line in markdown.components(separatedBy: "\n") {
            if line.hasPrefix("### ") {
                blocks.append(heading(3, text: String(line.dropFirst(4))))
            } else if line.hasPrefix("## ") {
                blocks.append(heading(2, text: String(line.dropFirst(3))))
            } else if line.hasPrefix("# ") {
                blocks.append(heading(1, text: String(line.dropFirst(2))))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                blocks.append(bulletedListItem(String(line.dropFirst(2))))
            } else if line == "---" || line == "***" || line == "___" {
                blocks.append(divider())
            } else if !line.isEmpty {
                // Split at 1900 chars to respect Notion's 2000-char rich_text limit
                var remaining = line
                while !remaining.isEmpty {
                    let chunk = String(remaining.prefix(1900))
                    remaining = String(remaining.dropFirst(1900))
                    blocks.append(paragraph(chunk))
                }
            }
        }
        return blocks
    }

    // MARK: - Block helpers

    private func paragraph(_ text: String) -> [String: Any] {
        ["object": "block", "type": "paragraph",
         "paragraph": ["rich_text": [["type": "text", "text": ["content": text]]]]]
    }

    private func heading(_ level: Int, text: String) -> [String: Any] {
        let type = "heading_\(level)"
        return ["object": "block", "type": type,
                type: ["rich_text": [["type": "text", "text": ["content": text]]]]]
    }

    private func bulletedListItem(_ text: String) -> [String: Any] {
        ["object": "block", "type": "bulleted_list_item",
         "bulleted_list_item": ["rich_text": [["type": "text", "text": ["content": text]]]]]
    }

    private func divider() -> [String: Any] {
        ["object": "block", "type": "divider", "divider": [:]]
    }

    private func toggle(_ title: String, children: [[String: Any]]) -> [String: Any] {
        ["object": "block", "type": "toggle",
         "toggle": [
            "rich_text": [["type": "text", "text": ["content": title]]],
            "children": children
         ]]
    }
}
