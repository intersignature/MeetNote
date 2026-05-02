import Foundation

enum ObsidianError: LocalizedError {
    case vaultNotConfigured
    case vaultNotAccessible(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .vaultNotConfigured: return "Obsidian vault path is not configured. Set it in Settings."
        case .vaultNotAccessible(let path): return "Cannot access vault at: \(path). Check permissions."
        case .writeFailed(let msg): return "Failed to write note: \(msg)"
        }
    }
}

final class ObsidianService {
    /// Builds an `obsidian://open` deep link so the note opens in Obsidian
    /// regardless of the system's default `.md` handler.
    static func deeplink(for fileURL: URL, vaultPath: String) -> URL? {
        guard !vaultPath.isEmpty else { return nil }
        let vaultURL = URL(fileURLWithPath: (vaultPath as NSString).expandingTildeInPath)
            .standardizedFileURL
        let file = fileURL.standardizedFileURL

        let vaultPathStr = vaultURL.path
        let filePathStr = file.path
        guard filePathStr.hasPrefix(vaultPathStr) else { return nil }

        var relative = String(filePathStr.dropFirst(vaultPathStr.count))
        while relative.hasPrefix("/") { relative.removeFirst() }
        guard !relative.isEmpty else { return nil }

        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "vault", value: vaultURL.lastPathComponent),
            URLQueryItem(name: "file", value: relative)
        ]
        return components.url
    }

    /// Writes a meeting note to the Obsidian vault. Returns the file URL.
    func save(meeting: Meeting, vaultPath: String, subfolder: String) throws -> URL {
        guard !vaultPath.isEmpty else {
            throw ObsidianError.vaultNotConfigured
        }

        let vaultURL = URL(fileURLWithPath: (vaultPath as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: vaultURL.path) else {
            throw ObsidianError.vaultNotAccessible(vaultURL.path)
        }

        let folderURL = subfolder.isEmpty
            ? vaultURL
            : vaultURL.appendingPathComponent(subfolder, isDirectory: true)

        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let fileURL = uniqueFileURL(in: folderURL, for: meeting)

        let content = buildNoteContent(meeting: meeting)

        do {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        } catch {
            throw ObsidianError.writeFailed(error.localizedDescription)
        }

        return fileURL
    }

    // MARK: - File Name

    /// Picks a filename that doesn't collide with an existing note — two
    /// meetings starting in the same minute would otherwise overwrite each
    /// other. Suffixes with ` (2)`, ` (3)`, … as needed.
    private func uniqueFileURL(in folder: URL, for meeting: Meeting) -> URL {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH.mm"
        let prefix = df.string(from: meeting.startedAt)
        let base = "\(prefix) - Meeting"

        let fm = FileManager.default
        var candidate = folder.appendingPathComponent("\(base).md")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) (\(suffix)).md")
            suffix += 1
        }
        return candidate
    }

    // MARK: - Content

    private func buildNoteContent(meeting: Meeting) -> String {
        var output = ""

        // Frontmatter
        output += "---\n"
        output += "created: \(iso8601(meeting.startedAt))\n"
        if let ended = meeting.endedAt {
            output += "ended: \(iso8601(ended))\n"
        }
        output += "duration: \(meeting.formattedDuration)\n"
        output += "type: meeting\n"
        if let url = meeting.sourceURL {
            output += "source: \(url)\n"
        }
        output += "tags: [meeting, auto-transcribed]\n"
        output += "---\n\n"

        // Title
        output += "# \(meeting.title)\n\n"

        // 📅 Date section — matches the AI-generated template style.
        output += "## 📅 Date\n"
        output += "\(meeting.displayDate) · \(meeting.formattedDuration)\n"
        if let url = meeting.sourceURL {
            output += "\n[\(url)](\(url))\n"
        }
        output += "\n"

        // AI-generated notes
        if let notes = meeting.notes, !notes.isEmpty {
            output += notes
            output += "\n\n"
        }

        // Transcript (collapsed)
        if let transcript = meeting.transcript, !transcript.isEmpty {
            output += "---\n\n"
            output += "## Full Transcript\n\n"
            output += "<details>\n<summary>Click to expand transcript</summary>\n\n"
            output += transcript
            output += "\n\n</details>\n"
        }

        return output
    }

    private func iso8601(_ date: Date) -> String {
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withInternetDateTime]
        return df.string(from: date)
    }
}
