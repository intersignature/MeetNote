import Foundation
import Combine
import SwiftUI

@MainActor
final class AppSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var autoDetectEnabled: Bool {
        didSet {
            defaults.set(autoDetectEnabled, forKey: Keys.autoDetect)
            Self.logChange("autoDetectEnabled", oldValue, autoDetectEnabled)
        }
    }

    @Published var autoStartOnDetect: Bool {
        didSet {
            defaults.set(autoStartOnDetect, forKey: Keys.autoStartOnDetect)
            Self.logChange("autoStartOnDetect", oldValue, autoStartOnDetect)
        }
    }

    @Published var captureMicrophone: Bool {
        didSet {
            defaults.set(captureMicrophone, forKey: Keys.captureMicrophone)
            Self.logChange("captureMicrophone", oldValue, captureMicrophone)
        }
    }

    @Published var captureSystemAudio: Bool {
        didSet {
            defaults.set(captureSystemAudio, forKey: Keys.captureSystemAudio)
            Self.logChange("captureSystemAudio", oldValue, captureSystemAudio)
        }
    }

    /// AVCaptureDevice.uniqueID of the selected mic. Empty string = system default.
    @Published var microphoneDeviceID: String {
        didSet {
            defaults.set(microphoneDeviceID, forKey: Keys.microphoneDeviceID)
            Self.logChange("microphoneDeviceID", oldValue, microphoneDeviceID)
        }
    }

    @Published var obsidianVaultPath: String {
        didSet {
            defaults.set(obsidianVaultPath, forKey: Keys.obsidianVault)
            Self.logChange("obsidianVaultPath", oldValue, obsidianVaultPath)
        }
    }

    /// SwiftUI TextField fires didSet on every keystroke. Only persistent
    /// settings logging is interesting — text-field-bound paths are excluded.
    @Published var obsidianSubfolder: String {
        didSet { defaults.set(obsidianSubfolder, forKey: Keys.obsidianSubfolder) }
    }

    @Published var notesProvider: NotesProvider {
        didSet {
            defaults.set(notesProvider.rawValue, forKey: Keys.notesProvider)
            Self.logChange("notesProvider", oldValue.rawValue, notesProvider.rawValue)
        }
    }

    @Published var claudeModel: String {
        didSet {
            defaults.set(claudeModel, forKey: Keys.claudeModel)
            Self.logChange("claudeModel", oldValue, claudeModel)
        }
    }

    @Published var openAIChatModel: String {
        didSet {
            defaults.set(openAIChatModel, forKey: Keys.openAIChatModel)
            Self.logChange("openAIChatModel", oldValue, openAIChatModel)
        }
    }

    @Published var whisperModel: String {
        didSet {
            defaults.set(whisperModel, forKey: Keys.whisperModel)
            Self.logChange("whisperModel", oldValue, whisperModel)
        }
    }

    @Published var transcriptLanguage: String {
        didSet {
            defaults.set(transcriptLanguage, forKey: Keys.transcriptLanguage)
            Self.logChange("transcriptLanguage", oldValue, transcriptLanguage)
        }
    }

    @Published var keepAudioFiles: Bool {
        didSet {
            defaults.set(keepAudioFiles, forKey: Keys.keepAudioFiles)
            Self.logChange("keepAudioFiles", oldValue, keepAudioFiles)
        }
    }

    // MARK: - Screen recording

    @Published var captureScreenVideo: Bool {
        didSet {
            defaults.set(captureScreenVideo, forKey: Keys.captureScreenVideo)
            Self.logChange("captureScreenVideo", oldValue, captureScreenVideo)
        }
    }

    @Published var videoSamplingMode: VideoSamplingMode {
        didSet {
            defaults.set(videoSamplingMode.rawValue, forKey: Keys.videoSamplingMode)
            Self.logChange("videoSamplingMode", oldValue.rawValue, videoSamplingMode.rawValue)
        }
    }

    /// Seconds between samples when `videoSamplingMode == .fixedInterval`.
    @Published var videoSampleIntervalSeconds: Int {
        didSet {
            defaults.set(videoSampleIntervalSeconds, forKey: Keys.videoSampleIntervalSeconds)
            Self.logChange("videoSampleIntervalSeconds", oldValue, videoSampleIntervalSeconds)
        }
    }

    /// "low" or "high". Low is ~85 image tokens/frame on OpenAI; high reads
    /// small text in slides but costs ~10x more.
    @Published var videoDetail: String {
        didSet {
            defaults.set(videoDetail, forKey: Keys.videoDetail)
            Self.logChange("videoDetail", oldValue, videoDetail)
        }
    }

    @Published var keepVideoFile: Bool {
        didSet {
            defaults.set(keepVideoFile, forKey: Keys.keepVideoFile)
            Self.logChange("keepVideoFile", oldValue, keepVideoFile)
        }
    }

    // MARK: - Notion

    @Published var saveDestination: SaveDestination {
        didSet {
            defaults.set(saveDestination.rawValue, forKey: Keys.saveDestination)
            Self.logChange("saveDestination", oldValue.rawValue, saveDestination.rawValue)
        }
    }

    /// Bound to a free-form TextField; we skip per-keystroke logging here too.
    @Published var notionDatabaseID: String {
        didSet { defaults.set(notionDatabaseID, forKey: Keys.notionDatabaseID) }
    }

    var notionAPIKey: String {
        get { KeychainHelper.shared.get(key: Keys.notionAPIKey) ?? "" }
        set {
            let wasEmpty = (KeychainHelper.shared.get(key: Keys.notionAPIKey) ?? "").isEmpty
            KeychainHelper.shared.set(key: Keys.notionAPIKey, value: newValue)
            objectWillChange.send()
            AppLogger.shared.info("notionAPIKey \(wasEmpty ? "(was empty)" : "(was set)") → \(newValue.isEmpty ? "<empty>" : "<set>")", tag: "Settings")
        }
    }

    /// CGDirectDisplayID of the monitor to capture. `0` = auto (main display at
    /// recording start). Persisted so "record the external monitor" survives
    /// across launches.
    @Published var selectedDisplayID: UInt32 {
        didSet {
            defaults.set(Int(selectedDisplayID), forKey: Keys.selectedDisplayID)
            Self.logChange("selectedDisplayID", oldValue, selectedDisplayID)
        }
    }

    // Keychain-stored keys
    var openAIKey: String {
        get { KeychainHelper.shared.get(key: Keys.openAIKey) ?? "" }
        set {
            let wasEmpty = (KeychainHelper.shared.get(key: Keys.openAIKey) ?? "").isEmpty
            KeychainHelper.shared.set(key: Keys.openAIKey, value: newValue)
            objectWillChange.send()
            AppLogger.shared.info("openAIKey \(wasEmpty ? "(was empty)" : "(was set)") → \(newValue.isEmpty ? "<empty>" : "<set>")", tag: "Settings")
        }
    }

    var anthropicKey: String {
        get { KeychainHelper.shared.get(key: Keys.anthropicKey) ?? "" }
        set {
            let wasEmpty = (KeychainHelper.shared.get(key: Keys.anthropicKey) ?? "").isEmpty
            KeychainHelper.shared.set(key: Keys.anthropicKey, value: newValue)
            objectWillChange.send()
            AppLogger.shared.info("anthropicKey \(wasEmpty ? "(was empty)" : "(was set)") → \(newValue.isEmpty ? "<empty>" : "<set>")", tag: "Settings")
        }
    }

    /// Skips noise from no-op assignments (SwiftUI bindings can fire
    /// didSet with the same value during view recomposition).
    private static func logChange<T: Equatable>(_ key: String, _ old: T, _ new: T) {
        guard old != new else { return }
        AppLogger.shared.info("\(key): \(old) → \(new)", tag: "Settings")
    }

    init() {
        self.autoDetectEnabled = defaults.object(forKey: Keys.autoDetect) as? Bool ?? true
        self.autoStartOnDetect = defaults.object(forKey: Keys.autoStartOnDetect) as? Bool ?? false
        self.captureMicrophone = defaults.object(forKey: Keys.captureMicrophone) as? Bool ?? true
        self.captureSystemAudio = defaults.object(forKey: Keys.captureSystemAudio) as? Bool ?? true
        self.microphoneDeviceID = defaults.string(forKey: Keys.microphoneDeviceID) ?? ""
        self.obsidianVaultPath = defaults.string(forKey: Keys.obsidianVault) ?? ""
        self.obsidianSubfolder = defaults.string(forKey: Keys.obsidianSubfolder) ?? "Meetings"
        let providerRaw = defaults.string(forKey: Keys.notesProvider) ?? NotesProvider.anthropic.rawValue
        self.notesProvider = NotesProvider(rawValue: providerRaw) ?? .anthropic
        self.claudeModel = defaults.string(forKey: Keys.claudeModel) ?? "claude-sonnet-4-5"
        self.openAIChatModel = defaults.string(forKey: Keys.openAIChatModel) ?? "gpt-4o-mini"
        self.whisperModel = defaults.string(forKey: Keys.whisperModel) ?? "whisper-1"
        self.transcriptLanguage = defaults.string(forKey: Keys.transcriptLanguage) ?? "auto"
        self.keepAudioFiles = defaults.object(forKey: Keys.keepAudioFiles) as? Bool ?? false
        self.captureScreenVideo = defaults.object(forKey: Keys.captureScreenVideo) as? Bool ?? false
        let modeRaw = defaults.string(forKey: Keys.videoSamplingMode) ?? VideoSamplingMode.slideChange.rawValue
        self.videoSamplingMode = VideoSamplingMode(rawValue: modeRaw) ?? .slideChange
        self.videoSampleIntervalSeconds = defaults.object(forKey: Keys.videoSampleIntervalSeconds) as? Int ?? 15
        self.videoDetail = defaults.string(forKey: Keys.videoDetail) ?? "low"
        self.keepVideoFile = defaults.object(forKey: Keys.keepVideoFile) as? Bool ?? false
        self.selectedDisplayID = UInt32(defaults.object(forKey: Keys.selectedDisplayID) as? Int ?? 0)
        let destRaw = defaults.string(forKey: Keys.saveDestination) ?? SaveDestination.obsidian.rawValue
        self.saveDestination = SaveDestination(rawValue: destRaw) ?? .obsidian
        self.notionDatabaseID = defaults.string(forKey: Keys.notionDatabaseID) ?? ""
    }

    var isConfigured: Bool {
        guard !openAIKey.isEmpty else { return false }
        if notesProvider == .anthropic, anthropicKey.isEmpty { return false }
        switch saveDestination {
        case .obsidian: return !obsidianVaultPath.isEmpty
        case .notion:   return !notionAPIKey.isEmpty && !notionDatabaseID.isEmpty
        case .both:     return !obsidianVaultPath.isEmpty && !notionAPIKey.isEmpty && !notionDatabaseID.isEmpty
        }
    }

    private enum Keys {
        static let autoDetect = "autoDetectEnabled"
        static let autoStartOnDetect = "autoStartOnDetect"
        static let captureMicrophone = "captureMicrophone"
        static let captureSystemAudio = "captureSystemAudio"
        static let microphoneDeviceID = "microphoneDeviceID"
        static let obsidianVault = "obsidianVaultPath"
        static let obsidianSubfolder = "obsidianSubfolder"
        static let notesProvider = "notesProvider"
        static let claudeModel = "claudeModel"
        static let openAIChatModel = "openAIChatModel"
        static let whisperModel = "whisperModel"
        static let transcriptLanguage = "transcriptLanguage"
        static let keepAudioFiles = "keepAudioFiles"
        static let captureScreenVideo = "captureScreenVideo"
        static let videoSamplingMode = "videoSamplingMode"
        static let videoSampleIntervalSeconds = "videoSampleIntervalSeconds"
        static let videoDetail = "videoDetail"
        static let keepVideoFile = "keepVideoFile"
        static let selectedDisplayID = "selectedDisplayID"
        static let openAIKey = "openAIAPIKey"
        static let anthropicKey = "anthropicAPIKey"
        static let saveDestination = "saveDestination"
        static let notionDatabaseID = "notionDatabaseID"
        static let notionAPIKey = "notionAPIKey"
    }
}
