import Foundation
import SwiftUI
import Combine
import AppKit
import AVFoundation
import UniformTypeIdentifiers

enum RecordingError: Equatable {
    case screenRecordingDenied
    case microphoneDenied
    case other(String)

    var message: String {
        switch self {
        case .screenRecordingDenied:
            return "Screen Recording permission is required to capture system audio. If the toggle is already on but this keeps appearing, remove MeetNote from the list, re-add it, then quit and relaunch."
        case .microphoneDenied:
            return "Microphone access is required. If the toggle is already on, remove MeetNote from the list and re-add it, then quit and relaunch."
        case .other(let msg):
            return msg
        }
    }

    var needsPermissionFlow: Bool {
        switch self {
        case .screenRecordingDenied, .microphoneDenied: return true
        case .other: return false
        }
    }

    var settingsURL: URL? {
        switch self {
        case .screenRecordingDenied:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .microphoneDenied:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .other:
            return nil
        }
    }
}

enum JobStatus: Equatable {
    case queued
    case transcribing(chunk: Int?, total: Int?)
    case samplingFrames
    case generatingNotes
    case savingToObsidian
    case savingToNotion
    case failed(String)

    var label: String {
        switch self {
        case .queued:           return "Waiting in queue…"
        case .transcribing(let c, let t):
            if let c, let t, t > 1 { return "Transcribing (\(c)/\(t))…" }
            return "Transcribing…"
        case .samplingFrames:   return "Sampling video frames…"
        case .generatingNotes:  return "Generating notes…"
        case .savingToObsidian: return "Saving to Obsidian…"
        case .savingToNotion:   return "Saving to Notion…"
        case .failed(let msg):  return "Failed: \(msg)"
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var isQueued: Bool {
        if case .queued = self { return true }
        return false
    }
}

struct ProcessingJob: Identifiable {
    let id: UUID
    var meeting: Meeting
    var status: JobStatus
    /// Individual track files captured during recording. Present when we can
    /// separate the user's mic from other participants' audio, enabling
    /// per-speaker transcription. `nil` for imports and single-source captures.
    var micAudioURL: URL?
    var systemAudioURL: URL?
}

enum RecordingState: Equatable {
    case idle
    case detecting          // Google Meet detected, waiting to start
    case recording
    case processing         // Transcribing + generating notes
    case error(RecordingError)

    var isActive: Bool {
        switch self {
        case .recording, .processing: return true
        default: return false
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var recordingState: RecordingState = .idle {
        didSet {
            guard oldValue != recordingState else { return }
            AppLogger.shared.info("State: \(Self.label(for: oldValue)) → \(Self.label(for: recordingState))", tag: "AppState")
        }
    }
    @Published var currentMeeting: Meeting?
    @Published var recentMeetings: [Meeting] = []
    @Published var detectedMeetingURL: String?
    @Published var recordingDuration: TimeInterval = 0
    @Published var processingStatus: String = ""
    @Published var processingJobs: [ProcessingJob] = []

    // Cached so Settings doesn't re-hit the API every time the window opens.
    @Published var openAIKeyValidation: KeyValidationState = .idle
    @Published var anthropicKeyValidation: KeyValidationState = .idle

    var settings: AppSettings
    private let detector: MeetingDetector
    private let recorder: AudioRecorder
    private let whisper: WhisperService
    private let claude: ClaudeService
    private let openAINotes: OpenAINotesService
    private let obsidian: ObsidianService
    private let notion: NotionService

    private var durationTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var isProcessing = false
    /// When the current `JobStatus` category for a given job started. Used to
    /// log per-phase durations (`transcribing took 47.2s`) without polluting
    /// the log with every chunk-progress tick within the same phase.
    private var jobPhaseStart: [UUID: Date] = [:]
    /// Guards against re-entry from rapid toggle (global shortcut double-
    /// press, or keyUp fires before the state transition lands).
    private var isStopping = false
    private var isStarting = false

    init() {
        self.settings = AppSettings()
        self.detector = MeetingDetector()
        self.recorder = AudioRecorder()
        self.whisper = WhisperService()
        self.claude = ClaudeService()
        self.openAINotes = OpenAINotesService()
        self.obsidian = ObsidianService()
        self.notion = NotionService()

        setupBindings()
        loadRecentMeetings()

        AppLogger.shared.info(Self.startupSummary(settings: settings), tag: "App")

        if settings.autoDetectEnabled {
            detector.startMonitoring()
        }
    }

    private static func startupSummary(settings: AppSettings) -> String {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
        let bundle = Bundle.main.bundleIdentifier ?? "?"
        let keys = "openai=\(!settings.openAIKey.isEmpty) anthropic=\(!settings.anthropicKey.isEmpty) notion=\(!settings.notionAPIKey.isEmpty)"
        let cfg = "provider=\(settings.notesProvider.rawValue) whisper=\(settings.whisperModel) claude=\(settings.claudeModel) gpt=\(settings.openAIChatModel) saveTo=\(settings.saveDestination.rawValue) capture=mic:\(settings.captureMicrophone)/sys:\(settings.captureSystemAudio)/video:\(settings.captureScreenVideo) autoDetect=\(settings.autoDetectEnabled)"
        return "Launched \(bundle) v\(version) (\(build)) — \(cfg) — keys: \(keys)"
    }

    private static func label(for state: RecordingState) -> String {
        switch state {
        case .idle:                    return "idle"
        case .detecting:               return "detecting"
        case .recording:               return "recording"
        case .processing:              return "processing"
        case .error(let err):          return "error(\(err.message.prefix(80)))"
        }
    }

    // MARK: - Bindings

    private func setupBindings() {
        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        detector.$meetingURL
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in
                guard let self else { return }
                let wasDetected = self.detectedMeetingURL != nil
                self.detectedMeetingURL = url
                if url != nil, self.recordingState == .idle {
                    self.recordingState = .detecting
                } else if url == nil, self.recordingState == .detecting {
                    self.recordingState = .idle
                }
                // Auto-start on first detection of a new meeting — guards
                // against re-firing when the same URL is re-emitted or when
                // we're already recording / processing.
                if url != nil, !wasDetected,
                   self.settings.autoStartOnDetect,
                   self.recordingState == .detecting {
                    self.startRecording()
                }
            }
            .store(in: &cancellables)

        settings.$autoDetectEnabled
            .sink { [weak self] enabled in
                if enabled {
                    self?.detector.startMonitoring()
                } else {
                    self?.detector.stopMonitoring()
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Recording Control

    func toggleRecording() {
        switch recordingState {
        case .idle, .detecting, .error:
            startRecording()
        case .recording:
            stopRecording()
        case .processing:
            break
        }
    }

    func startRecording() {
        guard !isStarting else { return }
        isStarting = true
        Task {
            defer { isStarting = false }
            do {
                let meeting = Meeting(
                    id: UUID(),
                    title: "Meeting \(DateFormatter.meetingTitle.string(from: Date()))",
                    startedAt: Date(),
                    sourceURL: detectedMeetingURL
                )
                currentMeeting = meeting
                recordingDuration = 0

                AppLogger.shared.info("Recording start requested — id=\(meeting.id) source=\(detectedMeetingURL ?? "manual")", tag: "AppState")
                try await recorder.startRecording(meetingID: meeting.id)

                recordingState = .recording
                startDurationTimer()
            } catch {
                AppLogger.shared.error("Recording start failed: \(error.localizedDescription)", tag: "AppState")
                currentMeeting = nil
                recordingDuration = 0
                recordingState = .error(Self.mapError(error))
            }
        }
    }

    private static func mapError(_ error: Error) -> RecordingError {
        if let err = error as? AudioRecorderError {
            switch err {
            case .screenCaptureUnavailable: return .screenRecordingDenied
            case .microphoneUnavailable:    return .microphoneDenied
            default: return .other(err.localizedDescription)
            }
        }
        return .other(error.localizedDescription)
    }

    func stopRecording() {
        guard !isStopping else { return }
        isStopping = true
        Task {
            defer { isStopping = false }
            stopDurationTimer()
            guard var meeting = currentMeeting else { return }

            recordingState = .processing
            processingStatus = "Finalizing audio…"

            let durationSnapshot = recordingDuration
            do {
                let result = try await recorder.stopRecording()
                meeting.endedAt = Date()
                meeting.audioFileURL = result.merged
                meeting.videoFileURL = result.video
                meeting.duration = recordingDuration

                AppLogger.shared.info("Recording stopped — id=\(meeting.id) duration=\(Int(durationSnapshot))s mic=\(result.mic != nil) system=\(result.system != nil) video=\(result.video != nil)", tag: "AppState")

                currentMeeting = nil
                recordingDuration = 0
                processingStatus = ""
                recordingState = detectedMeetingURL != nil ? .detecting : .idle

                let job = ProcessingJob(
                    id: meeting.id,
                    meeting: meeting,
                    status: .queued,
                    micAudioURL: result.mic,
                    systemAudioURL: result.system
                )
                processingJobs.append(job)
                drainQueue()
            } catch {
                AppLogger.shared.error("Recording stop failed: \(error.localizedDescription)", tag: "AppState")
                recordingState = .error(Self.mapError(error))
                processingStatus = ""
            }
        }
    }

    private func drainQueue() {
        guard !isProcessing else { return }
        guard let nextID = processingJobs.first(where: { $0.status.isQueued })?.id else { return }

        isProcessing = true
        Task { @MainActor in
            await self.processInBackground(jobID: nextID)
            self.isProcessing = false
            self.drainQueue()
        }
    }

    private func processInBackground(jobID: UUID) async {
        guard let job = processingJobs.first(where: { $0.id == jobID }),
              let audioURL = job.meeting.audioFileURL else { return }

        AppLogger.shared.info("Job \(jobID.uuidString.prefix(8)): processing started — audio=\(audioURL.lastPathComponent)", tag: "Job")
        Self.logJobSettingsSnapshot(jobID: jobID, settings: settings, hasMic: job.micAudioURL != nil, hasSystem: job.systemAudioURL != nil, hasVideo: job.meeting.videoFileURL != nil)

        do {
            setJobStatus(jobID, .transcribing(chunk: nil, total: nil))

            let transcript: String
            let labeledTranscript: String

            // When we have *both* mic and system tracks, transcribe them
            // independently (in parallel) so Claude/GPT can attribute each
            // line to the user vs. other participants.
            if let micURL = job.micAudioURL, let systemURL = job.systemAudioURL {
                async let micText = whisper.transcribe(
                    audioURL: micURL,
                    apiKey: settings.openAIKey,
                    model: settings.whisperModel,
                    language: settings.transcriptLanguage,
                    onProgress: nil
                )
                async let systemText = whisper.transcribe(
                    audioURL: systemURL,
                    apiKey: settings.openAIKey,
                    model: settings.whisperModel,
                    language: settings.transcriptLanguage,
                    onProgress: { [weak self] chunk, total in
                        Task { @MainActor in
                            self?.setJobStatus(jobID, .transcribing(chunk: chunk, total: total))
                        }
                    }
                )
                let (mic, system) = try await (micText, systemText)
                transcript = TranscriptFormatter.mergeTranscripts(mic: mic, system: system)
                labeledTranscript = TranscriptFormatter.buildLabeledTranscript(mic: mic, system: system)
            } else {
                let text = try await whisper.transcribe(
                    audioURL: audioURL,
                    apiKey: settings.openAIKey,
                    model: settings.whisperModel,
                    language: settings.transcriptLanguage,
                    onProgress: { [weak self] chunk, total in
                        Task { @MainActor in
                            self?.setJobStatus(jobID, .transcribing(chunk: chunk, total: total))
                        }
                    }
                )
                transcript = text
                labeledTranscript = text
            }
            updateJob(jobID) { $0.meeting.transcript = transcript }
            AppLogger.shared.info("Job \(jobID.uuidString.prefix(8)): transcript ready — chars=\(transcript.count) labeled=\(labeledTranscript.count) (≈\(labeledTranscript.count / 4) tokens)", tag: "Job")

            // A silent recording yields an empty transcript. Handing that to
            // Claude/GPT just makes them hallucinate a meeting that never
            // happened — surface the empty recording to the user instead.
            let hasContent = !labeledTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasContent else {
                setJobStatus(jobID, .failed("Transcript is empty. The recording may be silent."))
                return
            }

            let service: NotesService
            let notesKey: String
            let notesModel: String
            switch settings.notesProvider {
            case .anthropic:
                service = claude
                notesKey = settings.anthropicKey
                notesModel = settings.claudeModel
            case .openai:
                service = openAINotes
                notesKey = settings.openAIKey
                notesModel = settings.openAIChatModel
            }

            // Sample video frames when the user recorded screen + selected a
            // sampling mode — or when they imported a video file directly.
            var frames: [Data] = []
            let videoSource: URL? = {
                if let url = job.meeting.videoFileURL,
                   FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
                // Imported files land in `audioFileURL`; if it's actually a
                // video container, sample frames from it too.
                if let url = job.meeting.audioFileURL,
                   FileManager.default.fileExists(atPath: url.path),
                   let type = UTType(filenameExtension: url.pathExtension),
                   type.conforms(to: .movie) {
                    return url
                }
                return nil
            }()
            if let videoURL = videoSource {
                setJobStatus(jobID, .samplingFrames)
                let strategy: VideoSampler.Strategy
                switch settings.videoSamplingMode {
                case .fixedInterval:
                    strategy = .fixedInterval(seconds: Double(settings.videoSampleIntervalSeconds))
                case .slideChange:
                    strategy = .slideChange(
                        probeEveryNSeconds: 2,
                        hammingThreshold: 10
                    )
                }
                let sampled = await VideoSampler.sample(videoURL: videoURL, strategy: strategy)
                frames = sampled.map { $0.jpegData }
                AppLogger.shared.info("\(sampled.count) frame(s) from \(videoURL.lastPathComponent) via \(settings.videoSamplingMode.rawValue)", tag: "VideoSampler")
            }

            setJobStatus(jobID, .generatingNotes)

            guard let title = processingJobs.first(where: { $0.id == jobID })?.meeting.title else { return }
            let imageBytes = frames.reduce(0) { $0 + $1.count }
            AppLogger.shared.info("Job \(jobID.uuidString.prefix(8)): notes input — provider=\(settings.notesProvider.rawValue) model=\(notesModel) transcriptChars=\(labeledTranscript.count) images=\(frames.count) imagePayload=\(ByteCountFormatter.string(fromByteCount: Int64(imageBytes), countStyle: .file)) ≈\(labeledTranscript.count / 4 + frames.count * 1500)tok", tag: "Job")
            let notes = try await service.generateNotes(
                transcript: labeledTranscript,
                meetingTitle: title,
                apiKey: notesKey,
                model: notesModel,
                images: frames,
                imageDetail: settings.videoDetail
            )
            updateJob(jobID) { $0.meeting.notes = notes }
            AppLogger.shared.info("Job \(jobID.uuidString.prefix(8)): notes generated — chars=\(notes.count)", tag: "Job")

            guard var meeting = processingJobs.first(where: { $0.id == jobID })?.meeting else { return }
            let dest = settings.saveDestination

            if dest.savesToObsidian {
                setJobStatus(jobID, .savingToObsidian)
                let fileURL = try obsidian.save(
                    meeting: meeting,
                    vaultPath: settings.obsidianVaultPath,
                    subfolder: settings.obsidianSubfolder
                )
                meeting.obsidianFileURL = fileURL
                AppLogger.shared.info("Saved to Obsidian: \(fileURL.path)", tag: "Obsidian")
            }

            if dest.savesToNotion {
                setJobStatus(jobID, .savingToNotion)
                do {
                    let pageURL = try await notion.save(
                        meeting: meeting,
                        apiKey: settings.notionAPIKey,
                        databaseID: settings.notionDatabaseID
                    )
                    meeting.notionPageURL = pageURL
                    AppLogger.shared.info("Saved to Notion: \(pageURL.absoluteString)", tag: "Notion")
                } catch {
                    // When saving to both, Obsidian is already done — log and continue.
                    // When Notion is the sole destination, surface the failure.
                    if dest == .both {
                        AppLogger.shared.warn("Notion save failed (Obsidian already saved): \(error.localizedDescription)", tag: "Notion")
                    } else {
                        throw error
                    }
                }
            }

            // Per-track files are never kept — only the merged artifact is
            // user-facing.
            let fm = FileManager.default
            if let url = job.micAudioURL { try? fm.removeItem(at: url) }
            if let url = job.systemAudioURL { try? fm.removeItem(at: url) }

            // Imports can land the same file in both audioFileURL and
            // videoFileURL. Dedupe by path so we don't double-delete — and
            // keep the file if *either* toggle says keep.
            let audioPath = meeting.audioFileURL?.path
            let videoPath = meeting.videoFileURL?.path
            let sameFile = audioPath != nil && audioPath == videoPath

            if let videoURL = meeting.videoFileURL {
                let keep = settings.keepVideoFile || (sameFile && settings.keepAudioFiles)
                if !keep {
                    try? fm.removeItem(at: videoURL)
                    meeting.videoFileURL = nil
                    if sameFile { meeting.audioFileURL = nil }
                }
            }

            if let url = meeting.audioFileURL, !sameFile, !settings.keepAudioFiles {
                try? fm.removeItem(at: url)
                meeting.audioFileURL = nil
            }

            // Clean up the recording dir only if nothing inside is still kept.
            let recordingDir = audioURL.deletingLastPathComponent()
            if let remaining = try? fm.contentsOfDirectory(atPath: recordingDir.path),
               remaining.isEmpty {
                try? fm.removeItem(at: recordingDir)
            }

            recentMeetings.insert(meeting, at: 0)
            saveRecentMeetings()
            processingJobs.removeAll { $0.id == jobID }
            jobPhaseStart.removeValue(forKey: jobID)
            AppLogger.shared.info("Job \(jobID.uuidString.prefix(8)): completed — title=\"\(meeting.title)\"", tag: "Job")
        } catch {
            AppLogger.shared.error("Job \(jobID.uuidString.prefix(8)): failed — \(error.localizedDescription)", tag: "Job")
            setJobStatus(jobID, .failed(error.localizedDescription))
        }
    }

    /// Per-job snapshot of which knobs are in effect right now. Logged once
    /// at the top of `processInBackground` so debugging "this run" doesn't
    /// require correlating against the launch-time snapshot.
    private static func logJobSettingsSnapshot(jobID: UUID, settings: AppSettings, hasMic: Bool, hasSystem: Bool, hasVideo: Bool) {
        let prefix = jobID.uuidString.prefix(8)
        let provider = settings.notesProvider.rawValue
        let notesModel = settings.notesProvider == .anthropic ? settings.claudeModel : settings.openAIChatModel
        let line = "Job \(prefix): settings — notesProvider=\(provider) notesModel=\(notesModel) whisper=\(settings.whisperModel) lang=\(settings.transcriptLanguage) saveTo=\(settings.saveDestination.rawValue) tracks=mic:\(hasMic)/sys:\(hasSystem)/video:\(hasVideo) videoMode=\(settings.captureScreenVideo ? settings.videoSamplingMode.rawValue : "off") sampleEverySec=\(settings.videoSampleIntervalSeconds) detail=\(settings.videoDetail) keepAudio=\(settings.keepAudioFiles) keepVideo=\(settings.keepVideoFile) vault=\(settings.obsidianVaultPath.isEmpty ? "<empty>" : "set") notion=\(settings.notionDatabaseID.isEmpty ? "<empty>" : "set")"
        AppLogger.shared.info(line, tag: "Job")
    }

    private func updateJob(_ id: UUID, _ mutate: (inout ProcessingJob) -> Void) {
        guard let idx = processingJobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&processingJobs[idx])
    }

    /// Status-aware mutator that logs every category transition (so a status
    /// change like `transcribing → generatingNotes` produces one line) plus
    /// the prior phase's wall-clock duration. Sub-category transitions
    /// (`transcribing 1/5 → 2/5`) are skipped here — Whisper logs its own
    /// chunk progress.
    private func setJobStatus(_ id: UUID, _ newStatus: JobStatus) {
        guard let idx = processingJobs.firstIndex(where: { $0.id == id }) else { return }
        let oldStatus = processingJobs[idx].status
        processingJobs[idx].status = newStatus

        let oldCat = Self.statusCategory(oldStatus)
        let newCat = Self.statusCategory(newStatus)
        guard oldCat != newCat else { return }

        let now = Date()
        let prefix = id.uuidString.prefix(8)
        if let started = jobPhaseStart[id] {
            let dur = String(format: "%.2fs", now.timeIntervalSince(started))
            AppLogger.shared.info("Job \(prefix): \(oldCat) → \(newCat) (prev took \(dur))", tag: "Job")
        } else {
            AppLogger.shared.info("Job \(prefix): → \(newCat)", tag: "Job")
        }
        jobPhaseStart[id] = now
    }

    private static func statusCategory(_ s: JobStatus) -> String {
        switch s {
        case .queued:           return "queued"
        case .transcribing:     return "transcribing"
        case .samplingFrames:   return "samplingFrames"
        case .generatingNotes:  return "generatingNotes"
        case .savingToObsidian: return "savingToObsidian"
        case .savingToNotion:   return "savingToNotion"
        case .failed(let m):    return "failed(\(m.prefix(80)))"
        }
    }

    func dismissProcessingJob(_ id: UUID) {
        AppLogger.shared.info("Job \(id.uuidString.prefix(8)): dismissed by user", tag: "Job")
        jobPhaseStart.removeValue(forKey: id)
        if let job = processingJobs.first(where: { $0.id == id }) {
            // Failed-and-dismissed jobs never reach the cleanup branch in
            // processInBackground, so their temp files leak unless we
            // sweep them here.
            let fm = FileManager.default
            if let url = job.micAudioURL { try? fm.removeItem(at: url) }
            if let url = job.systemAudioURL { try? fm.removeItem(at: url) }
            if let url = job.meeting.audioFileURL { try? fm.removeItem(at: url) }
            if let url = job.meeting.videoFileURL { try? fm.removeItem(at: url) }
            let dir = (job.meeting.audioFileURL ?? job.meeting.videoFileURL)?.deletingLastPathComponent()
            if let dir,
               let remaining = try? fm.contentsOfDirectory(atPath: dir.path),
               remaining.isEmpty {
                try? fm.removeItem(at: dir)
            }
        }
        processingJobs.removeAll { $0.id == id }
    }

    func retryProcessingJob(_ id: UUID) {
        guard let job = processingJobs.first(where: { $0.id == id }) else { return }
        AppLogger.shared.info("Job \(id.uuidString.prefix(8)): retry requested", tag: "Job")
        // The audio files may have been wiped by "Clear Audio Cache" or a
        // manual tmp cleanup between the original failure and this retry.
        // Surface that as a clear failure message instead of re-queueing
        // something that will die the moment Whisper opens the file.
        let fm = FileManager.default
        if let url = job.meeting.audioFileURL, !fm.fileExists(atPath: url.path) {
            setJobStatus(id, .failed("Audio file no longer exists. Cannot retry."))
            return
        }
        // Reset phase clock so the next "took Xs" line measures the retry,
        // not the gap since the original failure.
        jobPhaseStart[id] = Date()
        setJobStatus(id, .queued)
        drainQueue()
    }

    func dismissError() {
        recordingState = .idle
    }

    func openSettingsPane(for error: RecordingError) {
        guard let url = error.settingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", path]
        try? process.run()
        NSApp.terminate(nil)
    }

    /// Clears all TCC permissions for this bundle (Screen Recording, Microphone,
    /// AppleEvents, etc.). The next launch will behave like a fresh install.
    func resetPermissions() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "All", bundleID]
        do {
            try reset.run()
            reset.waitUntilExit()
            AppLogger.shared.info("tccutil reset All \(bundleID) — exit \(reset.terminationStatus)", tag: "Permissions")
        } catch {
            AppLogger.shared.error("Failed to run tccutil: \(error.localizedDescription)", tag: "Permissions")
        }
    }

    func resetPermissionsAndRelaunch() {
        resetPermissions()
        relaunch()
    }

    // MARK: - Duration Timer

    private func startDurationTimer() {
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.recordingState == .recording else { return }
                self.recordingDuration += 1
            }
        }
    }

    private func stopDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = nil
    }

    // MARK: - Import

    func promptAndImportAudio() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        panel.message = "Select an audio or video file to transcribe"
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .mp3, .wav]
        if panel.runModal() == .OK, let url = panel.url {
            importAudioFile(url)
        }
    }

    func importAudioFile(_ sourceURL: URL) {
        Task {
            do {
                let id = UUID()
                let fm = FileManager.default
                let destDir = audioCacheDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

                let ext = sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension
                let destURL = destDir.appendingPathComponent("imported.\(ext)")
                try fm.copyItem(at: sourceURL, to: destURL)

                let asset = AVURLAsset(url: destURL)
                let cmDuration = (try? await asset.load(.duration)) ?? .zero
                let seconds = CMTimeGetSeconds(cmDuration)
                let duration = seconds.isFinite ? seconds : 0

                let rawTitle = sourceURL.deletingPathExtension().lastPathComponent
                // Prefer the source file's creation date so an imported
                // recording from last week shows up with the right timestamp
                // in history and in the Obsidian filename.
                let attrs = try? fm.attributesOfItem(atPath: sourceURL.path)
                let startedAt = (attrs?[.creationDate] as? Date) ?? Date()
                let endedAt = startedAt.addingTimeInterval(duration)
                var meeting = Meeting(
                    id: id,
                    title: rawTitle.isEmpty ? "Imported audio" : rawTitle,
                    startedAt: startedAt,
                    sourceURL: nil
                )
                meeting.endedAt = endedAt
                meeting.duration = duration
                meeting.audioFileURL = destURL
                // When the user imports a video file, populate videoFileURL
                // too so the history UI shows the "video" badge and the
                // reveal/open buttons. Both URLs point to the same file; the
                // cleanup logic later deduplicates before deleting.
                if let type = UTType(filenameExtension: destURL.pathExtension),
                   type.conforms(to: .movie) {
                    meeting.videoFileURL = destURL
                }

                let job = ProcessingJob(
                    id: id,
                    meeting: meeting,
                    status: .queued
                )
                processingJobs.append(job)
                AppLogger.shared.info("Imported file — id=\(id) source=\(sourceURL.lastPathComponent) duration=\(Int(duration))s", tag: "Import")
                drainQueue()
            } catch {
                AppLogger.shared.error("Import failed: \(error.localizedDescription)", tag: "Import")
                if case .idle = recordingState {
                    recordingState = .error(.other("Import failed: \(error.localizedDescription)"))
                }
            }
        }
    }

    // MARK: - Audio cache / history

    var audioCacheDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetNote", isDirectory: true)
    }

    func audioCacheSize() -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: audioCacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true, let size = values?.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    @discardableResult
    func clearAudioCache() -> Int {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: audioCacheDirectory,
            includingPropertiesForKeys: nil
        ) else { return 0 }

        var removed = 0
        let protectedIDs: Set<UUID> = {
            var s = Set<UUID>()
            if let id = currentMeeting?.id { s.insert(id) }
            for job in processingJobs { s.insert(job.id) }
            return s
        }()

        for url in contents {
            if let uuid = UUID(uuidString: url.lastPathComponent),
               protectedIDs.contains(uuid) { continue }
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }

        for i in recentMeetings.indices {
            if let url = recentMeetings[i].audioFileURL,
               !fm.fileExists(atPath: url.path) {
                recentMeetings[i].audioFileURL = nil
            }
            if let url = recentMeetings[i].videoFileURL,
               !fm.fileExists(atPath: url.path) {
                recentMeetings[i].videoFileURL = nil
            }
        }
        saveRecentMeetings()
        return removed
    }

    func openAudioCacheFolder() {
        try? FileManager.default.createDirectory(
            at: audioCacheDirectory,
            withIntermediateDirectories: true
        )
        NSWorkspace.shared.open(audioCacheDirectory)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func audioFileExists(_ meeting: Meeting) -> Bool {
        guard let url = meeting.audioFileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func videoFileExists(_ meeting: Meeting) -> Bool {
        guard let url = meeting.videoFileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func deleteMeeting(_ meeting: Meeting, alsoDeleteFiles: Bool = true) {
        if alsoDeleteFiles {
            let fm = FileManager.default
            if let audioURL = meeting.audioFileURL {
                try? fm.removeItem(at: audioURL)
            }
            if let videoURL = meeting.videoFileURL {
                try? fm.removeItem(at: videoURL)
            }
            // Clean up parent dir if it's now empty.
            let dir = (meeting.audioFileURL ?? meeting.videoFileURL)?.deletingLastPathComponent()
            if let dir,
               let remaining = try? fm.contentsOfDirectory(atPath: dir.path),
               remaining.isEmpty {
                try? fm.removeItem(at: dir)
            }
        }
        recentMeetings.removeAll { $0.id == meeting.id }
        saveRecentMeetings()
    }

    // MARK: - Persistence

    private var recentMeetingsURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("MeetNote", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("recent.json")
    }

    private func loadRecentMeetings() {
        guard let data = try? Data(contentsOf: recentMeetingsURL) else { return }
        do {
            recentMeetings = try JSONDecoder().decode([Meeting].self, from: data)
        } catch {
            // Per-item fallback: one corrupted meeting shouldn't wipe the
            // whole history. Log the top-level error so schema drift is
            // visible instead of silently empty.
            AppLogger.shared.warn("recent.json decode failed: \(error). Falling back to per-item decode.", tag: "AppState")
            let items = (try? JSONDecoder().decode([FailableMeeting].self, from: data)) ?? []
            recentMeetings = items.compactMap { $0.value }
            if items.count != recentMeetings.count {
                AppLogger.shared.warn("Dropped \(items.count - recentMeetings.count) unreadable meeting(s).", tag: "AppState")
            }
        }
    }

    private func saveRecentMeetings() {
        let trimmed = Array(recentMeetings.prefix(20))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        // .atomic prevents a crash mid-write from leaving a half-written
        // recent.json that loadRecentMeetings would then silently drop.
        do {
            try data.write(to: recentMeetingsURL, options: .atomic)
        } catch {
            AppLogger.shared.error("Failed to persist recent.json: \(error.localizedDescription)", tag: "AppState")
        }
    }
}

private extension DateFormatter {
    static let meetingTitle: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MMM d, HH:mm"
        return df
    }()
}

/// Wrapper that swallows decode errors so a single broken entry doesn't take
/// the entire history array with it.
private struct FailableMeeting: Decodable {
    let value: Meeting?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.value = try? container.decode(Meeting.self)
    }
}
