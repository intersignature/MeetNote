import Foundation
import AppKit
import Combine

/// Detects Google Meet sessions by polling active browser tabs via AppleScript.
@MainActor
final class MeetingDetector: ObservableObject {
    @Published private(set) var meetingURL: String?

    private var timer: Timer?
    private let pollInterval: TimeInterval = 5.0

    private let supportedBrowsers: [BrowserApp] = [
        .init(name: "Google Chrome", bundleID: "com.google.Chrome"),
        .init(name: "Arc", bundleID: "company.thebrowser.Browser"),
        .init(name: "Brave Browser", bundleID: "com.brave.Browser"),
        .init(name: "Safari", bundleID: "com.apple.Safari"),
        .init(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac")
    ]

    /// Snapshot of the last poll outcome so we only log changes — at one
    /// poll every 5s the log would otherwise gain 720 noise lines per hour.
    private var lastBrowsers: Set<String> = []
    private var lastErrors: [String: String] = [:]
    private var pollCount: Int = 0

    func startMonitoring() {
        guard timer == nil else {
            AppLogger.shared.info("startMonitoring called while already running — ignored", tag: "Detector")
            return
        }
        let names = supportedBrowsers.map(\.name).joined(separator: ",")
        AppLogger.shared.info("Started monitoring (poll every \(Int(pollInterval))s, browsers=\(names))", tag: "Detector")
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        poll()
    }

    func stopMonitoring() {
        guard timer != nil else { return }
        AppLogger.shared.info("Stopped monitoring (after \(pollCount) poll(s))", tag: "Detector")
        timer?.invalidate()
        timer = nil
        meetingURL = nil
        lastBrowsers = []
        lastErrors = [:]
        pollCount = 0
    }

    // MARK: - Polling

    private func poll() {
        pollCount += 1
        let runningBrowsers = runningSupportedBrowsers()
        let runningSet = Set(runningBrowsers.map(\.name))

        // Diff "browsers running" — log only when the set changes.
        if runningSet != lastBrowsers {
            let added = runningSet.subtracting(lastBrowsers)
            let removed = lastBrowsers.subtracting(runningSet)
            var parts: [String] = []
            if !added.isEmpty {
                parts.append("opened: \(added.sorted().joined(separator: ","))")
            }
            if !removed.isEmpty {
                parts.append("closed: \(removed.sorted().joined(separator: ","))")
            }
            if runningSet.isEmpty {
                parts.append("none running")
            }
            AppLogger.shared.info("Browsers \(parts.joined(separator: " / "))", tag: "Detector")
            lastBrowsers = runningSet
        }

        var foundURL: String?
        var foundBrowser: String?
        var newErrors: [String: String] = [:]

        for browser in runningBrowsers {
            let result = queryBrowserForMeetURL(browser)
            switch result {
            case .url(let url):
                if foundURL == nil {
                    foundURL = url
                    foundBrowser = browser.name
                }
            case .none:
                break
            case .error(let label, let raw):
                newErrors[browser.name] = label
                // Log every distinct (browser, error-label) transition. Avoid
                // spamming the same error every 5s by gating on lastErrors.
                if lastErrors[browser.name] != label {
                    AppLogger.shared.warn("AppleScript \(browser.name) error: \(label) — \(raw)", tag: "Detector")
                }
            }
            if foundURL != nil { break }
        }

        // Log when a previously erroring browser starts working again.
        for (name, prevLabel) in lastErrors where newErrors[name] == nil {
            AppLogger.shared.info("AppleScript \(name) error cleared (was: \(prevLabel))", tag: "Detector")
        }
        lastErrors = newErrors

        if foundURL != meetingURL {
            if let foundURL {
                AppLogger.shared.info("Detected meeting: \(foundURL) via \(foundBrowser ?? "?")", tag: "Detector")
            } else {
                AppLogger.shared.info("Meeting URL cleared (tab closed or navigated away)", tag: "Detector")
            }
            meetingURL = foundURL
        }
    }

    private func runningSupportedBrowsers() -> [BrowserApp] {
        let runningBundleIDs = Set(
            NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
        )
        return supportedBrowsers.filter { runningBundleIDs.contains($0.bundleID) }
    }

    private enum QueryResult {
        case url(String)
        case none
        case error(label: String, raw: String)
    }

    private func queryBrowserForMeetURL(_ browser: BrowserApp) -> QueryResult {
        let script: String
        if browser.name == "Safari" {
            script = """
            tell application "Safari"
                repeat with w in windows
                    repeat with t in tabs of w
                        set tabURL to URL of t
                        if tabURL contains "meet.google.com/" then
                            return tabURL
                        end if
                    end repeat
                end repeat
                return ""
            end tell
            """
        } else {
            // Chrome-compatible browsers (Chrome, Arc, Brave, Edge)
            script = """
            tell application "\(browser.name)"
                repeat with w in windows
                    repeat with t in tabs of w
                        set tabURL to URL of t
                        if tabURL contains "meet.google.com/" then
                            return tabURL
                        end if
                    end repeat
                end repeat
                return ""
            end tell
            """
        }

        var error: NSDictionary?
        guard let appleScript = NSAppleScript(source: script) else {
            return .error(label: "compile-failed", raw: "NSAppleScript init returned nil")
        }
        let result = appleScript.executeAndReturnError(&error)

        if let error {
            return .error(
                label: Self.classifyAppleScriptError(error),
                raw: Self.formatAppleScriptError(error)
            )
        }

        let urlString = result.stringValue ?? ""
        guard !urlString.isEmpty,
              urlString.contains("meet.google.com/"),
              !urlString.hasSuffix("meet.google.com/") else {
            return .none
        }

        // Exclude landing page (e.g. "https://meet.google.com/" or "https://meet.google.com/landing")
        guard urlString.range(of: "meet\\.google\\.com/[a-z]{3,4}-[a-z]{4}-[a-z]{3,4}",
                              options: .regularExpression) != nil else {
            return .none
        }

        return .url(urlString)
    }

    /// Maps the most-common AppleScript / OSA error codes to a stable label
    /// so the log lines group nicely when grepping. Anything we don't
    /// recognize falls through to `code=N`.
    private static func classifyAppleScriptError(_ error: NSDictionary) -> String {
        let code = (error["NSAppleScriptErrorNumber"] as? NSNumber)?.intValue ?? 0
        switch code {
        case -1743, -10004:  return "automation-permission-denied"
        case -1712:          return "timed-out"
        case -1728:          return "object-not-found"
        case -1708:          return "event-not-handled"
        case -600:           return "app-not-running"
        case -609:           return "connection-invalid"
        case 0:              return "ok"
        default:             return "code=\(code)"
        }
    }

    private static func formatAppleScriptError(_ error: NSDictionary) -> String {
        let code = (error["NSAppleScriptErrorNumber"] as? NSNumber)?.intValue ?? 0
        let msg = (error["NSAppleScriptErrorMessage"] as? String) ?? "(no message)"
        let app = (error["NSAppleScriptErrorAppName"] as? String) ?? "?"
        return "code=\(code) app=\(app) msg=\"\(msg)\""
    }
}

private struct BrowserApp {
    let name: String
    let bundleID: String
}
