import Foundation

/// Plain-text app log written to
/// `~/Library/Application Support/MeetNote/Logs/meetnote-YYYY-MM-DD.log`.
///
/// Daily rotation, 7-day retention. All public methods enqueue to a serial
/// background queue so the call site never blocks on disk I/O. Mirrors every
/// line to `NSLog` so Console.app stays useful for live debugging.
final class AppLogger {
    static let shared = AppLogger()

    enum Level: String {
        case info  = "INFO "
        case warn  = "WARN "
        case error = "ERROR"
        case http  = "HTTP "
    }

    private let queue = DispatchQueue(label: "com.meetnote.applogger", qos: .utility)
    private let fm = FileManager.default
    private let timestampFormatter: DateFormatter
    private let dayFormatter: DateFormatter
    private let retainDays = 7
    private var currentDay: String?

    private init() {
        timestampFormatter = DateFormatter()
        timestampFormatter.locale = Locale(identifier: "en_US_POSIX")
        timestampFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"

        dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"

        queue.async { [weak self] in self?.pruneOldFiles() }
    }

    // MARK: - Public API

    func info(_ message: @autoclosure () -> String, tag: String = "App") {
        write(level: .info, tag: tag, message: message())
    }

    func warn(_ message: @autoclosure () -> String, tag: String = "App") {
        write(level: .warn, tag: tag, message: message())
    }

    func error(_ message: @autoclosure () -> String, tag: String = "App") {
        write(level: .error, tag: tag, message: message())
    }

    /// Logs an outbound HTTP request. Returns the start time so the caller can
    /// pair it with the matching response and compute duration.
    @discardableResult
    func logRequest(
        tag: String,
        method: String,
        url: URL?,
        bodySize: Int? = nil,
        extra: String? = nil
    ) -> Date {
        var parts = ["\(method) \(url?.absoluteString ?? "?")"]
        if let bodySize { parts.append("body=\(formatBytes(bodySize))") }
        if let extra, !extra.isEmpty { parts.append(extra) }
        write(level: .http, tag: tag, message: "→ " + parts.joined(separator: " "))
        return Date()
    }

    func logResponse(
        tag: String,
        started: Date,
        status: Int,
        bodySize: Int? = nil,
        message: String? = nil
    ) {
        let dur = Date().timeIntervalSince(started)
        var parts = ["\(status) in \(String(format: "%.2fs", dur))"]
        if let bodySize { parts.append("body=\(formatBytes(bodySize))") }
        if let message, !message.isEmpty {
            // Cap message length so a 100KB error body doesn't bloat the log.
            let trimmed = redact(message).replacingOccurrences(of: "\n", with: " ")
            let capped = trimmed.count > 400 ? String(trimmed.prefix(400)) + "…" : trimmed
            parts.append("msg=\(capped)")
        }
        write(level: .http, tag: tag, message: "← " + parts.joined(separator: " "))
    }

    func logResponseError(tag: String, started: Date, error: Error) {
        let dur = Date().timeIntervalSince(started)
        write(level: .http,
              tag: tag,
              message: "← network-error in \(String(format: "%.2fs", dur)): \(error.localizedDescription)")
    }

    // MARK: - Filesystem

    var logsDirectory: URL {
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport
            .appendingPathComponent("MeetNote", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func todayLogURL() -> URL {
        logsDirectory.appendingPathComponent("meetnote-\(dayFormatter.string(from: Date())).log")
    }

    // MARK: - Internals

    private func write(level: Level, tag: String, message: String) {
        let now = Date()
        let stamp = timestampFormatter.string(from: now)
        let line = "[\(stamp)] [\(level.rawValue)] [\(tag)] \(message)\n"
        // Mirror to syslog so Console.app stays useful even when the app crashed
        // before flushing the file.
        NSLog("%@", "[\(level.rawValue)] [\(tag)] \(message)")
        queue.async { [weak self] in self?.append(line, on: now) }
    }

    private func append(_ line: String, on date: Date) {
        let day = dayFormatter.string(from: date)
        let url = logsDirectory.appendingPathComponent("meetnote-\(day).log")

        if currentDay != day {
            currentDay = day
            pruneOldFiles()
        }

        guard let data = line.data(using: .utf8) else { return }

        if fm.fileExists(atPath: url.path) {
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                // Swallow — logging failures must never crash the host app.
            }
        } else {
            let header = "# MeetNote log — \(day)\n"
            let initial = (header + line).data(using: .utf8) ?? data
            try? initial.write(to: url, options: .atomic)
        }
    }

    private func pruneOldFiles() {
        guard let entries = try? fm.contentsOfDirectory(
            at: logsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-Double(retainDays) * 86_400)
        for url in entries where url.pathExtension == "log" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// Best-effort secret scrubbing. Catches the obvious shapes (OpenAI sk-*,
    /// Anthropic sk-ant-*, Notion secret_*, generic Bearer tokens). Anything
    /// that slips through is bounded by the 400-char message cap.
    private func redact(_ s: String) -> String {
        var result = s
        let patterns = [
            "sk-ant-[A-Za-z0-9_\\-]{6,}",
            "sk-[A-Za-z0-9_\\-]{6,}",
            "secret_[A-Za-z0-9_\\-]{6,}",
            "Bearer\\s+[A-Za-z0-9_\\-\\.]{6,}"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(
                    in: result,
                    range: range,
                    withTemplate: "***"
                )
            }
        }
        return result
    }

    private func formatBytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }
}
