import Foundation
import AppKit
import AVFoundation
import ScreenCaptureKit
import CoreMedia
import CoreGraphics

/// Output of a recording session. `merged` is always present; `mic` / `system`
/// are non-nil when that track was actually captured, so downstream code can
/// transcribe them independently for speaker attribution. `video` is present
/// when screen capture was enabled in settings — it already contains its own
/// audio tracks muxed in.
struct RecordingResult {
    let merged: URL
    let mic: URL?
    let system: URL?
    let video: URL?
}

enum AudioRecorderError: LocalizedError {
    case screenCaptureUnavailable
    case microphoneUnavailable
    case noAudioRecorded
    case exportFailed(String)
    case setupFailed(String)

    var errorDescription: String? {
        switch self {
        case .screenCaptureUnavailable: return "Screen recording permission is required to capture system audio."
        case .microphoneUnavailable: return "Microphone access is required. Grant permission in System Settings."
        case .noAudioRecorded: return "No audio was recorded."
        case .exportFailed(let msg): return "Audio export failed: \(msg)"
        case .setupFailed(let msg): return "Audio setup failed: \(msg)"
        }
    }
}

/// Captures system audio via ScreenCaptureKit and microphone via AVCaptureSession.
/// Both streams write AAC m4a in real-time to minimize disk usage for long recordings.
/// Merged into a single m4a via AVMutableComposition at the end.
///
/// Disk usage (per hour):
/// - System audio: AAC 64kbps stereo ≈ 28 MB/hr
/// - Microphone:   AAC 64kbps mono   ≈ 28 MB/hr
/// - Total for a 3-hour meeting: ~170 MB intermediate + ~85 MB final
@MainActor
final class AudioRecorder: NSObject {
    // MARK: - System audio + video (ScreenCaptureKit)
    private var stream: SCStream?
    private var systemAudioWriter: AVAssetWriter?
    private var systemAudioInput: AVAssetWriterInput?
    private var systemAudioOutput: SystemAudioOutput?
    private var systemWriterStarted = false

    private var videoWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var videoOutput: VideoFrameOutput?
    private var videoWriterStarted = false
    private var videoURL: URL?

    // MARK: - Microphone (AVCaptureSession → AAC)
    private var captureSession: AVCaptureSession?
    private var micWriter: AVAssetWriter?
    private var micInput: AVAssetWriterInput?
    private var micDataOutput: AVCaptureAudioDataOutput?
    private var micDelegate: MicOutputHandler?
    private var micWriterStarted = false

    // MARK: - Paths
    private var recordingDir: URL?
    private var systemAudioURL: URL?
    private var micAudioURL: URL?

    // MARK: - State
    private var isRecording = false

    private var settings: AppSettings { AppState.shared.settings }

    // MARK: - Public API

    func startRecording(meetingID: UUID) async throws {
        guard !isRecording else { return }

        // Refuse to "record nothing" — otherwise the timer runs and the user
        // only discovers the misconfiguration at stop time via an obscure
        // "No audio recorded" error.
        guard settings.captureSystemAudio
                || settings.captureMicrophone
                || settings.captureScreenVideo else {
            throw AudioRecorderError.setupFailed("Enable at least one of Microphone, System Audio, or Screen Video in Settings.")
        }

        AppLogger.shared.info("startRecording — mic=\(settings.captureMicrophone) sys=\(settings.captureSystemAudio) video=\(settings.captureScreenVideo) meetingID=\(meetingID.uuidString.prefix(8))", tag: "AudioRecorder")

        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetNote", isDirectory: true)
            .appendingPathComponent(meetingID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        recordingDir = baseDir

        systemWriterStarted = false
        micWriterStarted = false
        videoWriterStarted = false
        videoURL = nil

        // ScreenCaptureKit drives both system audio and screen video, so we
        // need the screen-capture path whenever either is enabled.
        //
        // If any step throws, tear down whatever did start — otherwise a
        // half-started SCStream keeps writing to disk in the background.
        do {
            if settings.captureSystemAudio || settings.captureScreenVideo {
                try await startScreenCapture(in: baseDir)
            }

            if settings.captureMicrophone {
                try await startMicrophoneCapture(in: baseDir)
            }
        } catch {
            await cleanupPartialSetup()
            throw error
        }

        isRecording = true
    }

    /// Reverses whatever startRecording managed to wire up before a later
    /// step threw. Mirrors `stopRecording` minus the merge step.
    private func cleanupPartialSetup() async {
        captureSession?.stopRunning()
        captureSession = nil

        if let input = micInput { input.markAsFinished() }
        if let writer = micWriter { await writer.finishWriting() }
        micInput = nil
        micWriter = nil
        micDataOutput = nil
        micDelegate = nil
        micWriterStarted = false

        if let stream { try? await stream.stopCapture() }
        stream = nil

        if let input = systemAudioInput { input.markAsFinished() }
        if let writer = systemAudioWriter { await writer.finishWriting() }
        systemAudioInput = nil
        systemAudioWriter = nil
        systemAudioOutput = nil
        systemWriterStarted = false

        if let input = videoInput { input.markAsFinished() }
        if let writer = videoWriter { await writer.finishWriting() }
        videoInput = nil
        videoWriter = nil
        videoOutput = nil
        videoWriterStarted = false

        // The meeting-level dir holds the partial m4a/mp4 files. Nuke the
        // whole thing — nothing in it is user-facing yet.
        if let dir = recordingDir {
            try? FileManager.default.removeItem(at: dir)
        }
        recordingDir = nil
        systemAudioURL = nil
        micAudioURL = nil
        videoURL = nil
    }

    func stopRecording() async throws -> RecordingResult {
        guard isRecording else { throw AudioRecorderError.noAudioRecorded }
        isRecording = false
        AppLogger.shared.info("stopRecording — finalizing writers", tag: "AudioRecorder")

        // Stop mic capture session
        captureSession?.stopRunning()
        captureSession = nil

        if let input = micInput { input.markAsFinished() }
        if let writer = micWriter { await writer.finishWriting() }
        micInput = nil
        micWriter = nil
        micDataOutput = nil
        micDelegate = nil

        // Stop system audio + video stream
        if let stream { try? await stream.stopCapture() }
        stream = nil

        if let input = systemAudioInput { input.markAsFinished() }
        if let writer = systemAudioWriter { await writer.finishWriting() }
        systemAudioInput = nil
        systemAudioWriter = nil
        systemAudioOutput = nil

        if let input = videoInput { input.markAsFinished() }
        if let writer = videoWriter { await writer.finishWriting() }
        videoInput = nil
        videoWriter = nil
        videoOutput = nil

        return try await mergeAudioFiles()
    }

    // MARK: - System Audio (ScreenCaptureKit)

    private static func loadShareableContent(maxAttempts: Int = 3) async throws -> SCShareableContent {
        var lastError: Error?
        for attempt in 1...maxAttempts {
            do {
                return try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: true
                )
            } catch {
                lastError = error
                let ns = error as NSError
                AppLogger.shared.warn("SCShareableContent attempt \(attempt) failed: domain=\(ns.domain) code=\(ns.code) — \(error.localizedDescription)", tag: "AudioRecorder")

                // Code -3801 / "TCC" / "Not authorized" are the permission-denied cases.
                let isDenied = ns.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain"
                    && (ns.code == -3801 || ns.code == -3812)
                if isDenied { throw AudioRecorderError.screenCaptureUnavailable }

                if attempt < maxAttempts {
                    try? await Task.sleep(nanoseconds: 400_000_000) // 0.4s
                }
            }
        }
        throw AudioRecorderError.setupFailed("ScreenCaptureKit unavailable: \(lastError?.localizedDescription ?? "unknown")")
    }

    private func startScreenCapture(in dir: URL) async throws {
        let captureAudio = settings.captureSystemAudio
        let captureVideo = settings.captureScreenVideo

        if captureAudio {
            let audioURL = dir.appendingPathComponent("system.m4a")
            systemAudioURL = audioURL

            let writer = try AVAssetWriter(outputURL: audioURL, fileType: .m4a)
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 48000,
                AVEncoderBitRateKey: 64000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true

            guard writer.canAdd(input) else {
                throw AudioRecorderError.setupFailed("Cannot add system audio input")
            }
            writer.add(input)
            systemAudioWriter = writer
            systemAudioInput = input
        }

        // Preflight: check whether *this* binary has TCC screen-capture access.
        // Rebuilding in Xcode changes signature, which can invalidate a
        // previously-granted permission even though the Settings toggle is on.
        if !CGPreflightScreenCaptureAccess() {
            // Triggers system prompt on first ask; no-op if previously denied.
            _ = CGRequestScreenCaptureAccess()
            let bundleID = Bundle.main.bundleIdentifier ?? "unknown"
            AppLogger.shared.error("Screen capture preflight failed — bundle \(bundleID) at \(Bundle.main.bundlePath). Re-grant in System Settings → Privacy → Screen Recording.", tag: "AudioRecorder")
            throw AudioRecorderError.screenCaptureUnavailable
        }

        // SCKit can throw transient errors even with permission; retry briefly.
        let content = try await Self.loadShareableContent()

        let preferredID = settings.selectedDisplayID
        let display: SCDisplay
        if preferredID != 0,
           let match = content.displays.first(where: { $0.displayID == preferredID }) {
            display = match
        } else if let first = content.displays.first {
            if preferredID != 0 {
                AppLogger.shared.warn("Preferred display \(preferredID) not available — falling back to \(first.displayID)", tag: "AudioRecorder")
            }
            display = first
        } else {
            throw AudioRecorderError.setupFailed("No display found")
        }

        AppLogger.shared.info("Display picked — id=\(display.displayID) \(display.width)x\(display.height) (preferred=\(preferredID))", tag: "AudioRecorder")

        let videoSize = captureVideo
            ? Self.scaledVideoSize(displayWidth: display.width, displayHeight: display.height)
            : (width: 2, height: 2)

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = captureAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        config.width = videoSize.width
        config.height = videoSize.height
        // minimumFrameInterval caps fps: 1/5 → 5 fps. When video is off we
        // still have to consume screen frames (SCKit requires it) but at 1 fps
        // to minimize wasted work.
        config.minimumFrameInterval = captureVideo
            ? CMTime(value: 1, timescale: 5)
            : CMTime(value: 1, timescale: 1)

        if captureVideo {
            try setupVideoWriter(in: dir, width: videoSize.width, height: videoSize.height)
        }

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        stream = scStream

        let queue = DispatchQueue(label: "meetnote.screen-capture")

        if captureAudio {
            let audioOutput = SystemAudioOutput { [weak self] buffer in
                Task { @MainActor in self?.handleSystemAudio(buffer) }
            }
            systemAudioOutput = audioOutput
            try scStream.addStreamOutput(audioOutput, type: .audio, sampleHandlerQueue: queue)
        }

        if captureVideo {
            let frameOutput = VideoFrameOutput { [weak self] buffer in
                Task { @MainActor in self?.handleVideoFrame(buffer) }
            }
            videoOutput = frameOutput
            try scStream.addStreamOutput(frameOutput, type: .screen, sampleHandlerQueue: queue)
            systemAudioOutput?.screenOutputHolder = frameOutput
        } else {
            // SCKit still requires a .screen consumer even when we only want
            // audio — attach a no-op sink to keep the buffers flowing.
            let screenOutput = ScreenNoOpOutput()
            try scStream.addStreamOutput(screenOutput, type: .screen, sampleHandlerQueue: queue)
            systemAudioOutput?.screenOutputHolder = screenOutput
        }

        try await scStream.startCapture()
    }

    /// Scales the display down so the long edge is at most 1280px, preserving
    /// aspect ratio. Even-sized for H.264 encoder happiness.
    private static func scaledVideoSize(displayWidth: Int, displayHeight: Int) -> (width: Int, height: Int) {
        let maxEdge = 1280
        let w = displayWidth
        let h = displayHeight
        guard w > 0, h > 0 else { return (1280, 800) }
        if max(w, h) <= maxEdge {
            return (w & ~1, h & ~1)
        }
        let scale = Double(maxEdge) / Double(max(w, h))
        let sw = Int(Double(w) * scale) & ~1
        let sh = Int(Double(h) * scale) & ~1
        return (sw, sh)
    }

    private func setupVideoWriter(in dir: URL, width: Int, height: Int) throws {
        let url = dir.appendingPathComponent("video.mp4")
        videoURL = url
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 800_000,           // ~800 kbps @ 5fps 720p
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 25             // keyframe every 5s @ 5fps
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = true

        guard writer.canAdd(input) else {
            throw AudioRecorderError.setupFailed("Cannot add video input")
        }
        writer.add(input)
        videoWriter = writer
        videoInput = input
    }

    private func handleVideoFrame(_ sampleBuffer: CMSampleBuffer) {
        guard let writer = videoWriter, let input = videoInput else { return }

        if !videoWriterStarted {
            writer.startWriting()
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            videoWriterStarted = true
        }

        if input.isReadyForMoreMediaData {
            input.append(sampleBuffer)
        }
    }

    private func handleSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let writer = systemAudioWriter,
              let input = systemAudioInput else { return }

        if !systemWriterStarted {
            writer.startWriting()
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            systemWriterStarted = true
        }

        if input.isReadyForMoreMediaData {
            input.append(sampleBuffer)
        }
    }

    // MARK: - Display discovery

    struct DisplayOption: Identifiable, Hashable {
        let id: UInt32          // CGDirectDisplayID
        let name: String        // NSScreen.localizedName or fallback
        let width: Int
        let height: Int
        let isPrimary: Bool
    }

    /// Enumerates active displays via CoreGraphics and resolves friendly names
    /// by matching `CGDirectDisplayID` against `NSScreen.deviceDescription`.
    /// Sync (cheap) — the Settings picker can call this on every open.
    static func availableDisplays() -> [DisplayOption] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return []
        }
        let primary = CGMainDisplayID()
        return ids.map { id in
            DisplayOption(
                id: id,
                name: displayName(for: id),
                width: Int(CGDisplayPixelsWide(id)),
                height: Int(CGDisplayPixelsHigh(id)),
                isPrimary: id == primary
            )
        }
    }

    private static func displayName(for id: CGDirectDisplayID) -> String {
        for screen in NSScreen.screens {
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            if let num = screen.deviceDescription[key] as? NSNumber,
               num.uint32Value == id {
                return screen.localizedName
            }
        }
        return "Display \(id)"
    }

    // MARK: - Microphone device discovery

    struct MicrophoneOption: Identifiable, Hashable {
        let id: String          // AVCaptureDevice.uniqueID
        let name: String        // localizedName
    }

    /// Lists all available audio input devices (built-in + external).
    static func availableMicrophones() -> [MicrophoneOption] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) {
            types = [.microphone, .external]
        } else {
            types = [.builtInMicrophone, .externalUnknown]
        }
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .audio,
            position: .unspecified
        )
        return session.devices.map { MicrophoneOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// Returns the preferred device if present; falls back to system default.
    static func resolveMicrophone(preferredID: String) -> AVCaptureDevice? {
        if !preferredID.isEmpty, let dev = AVCaptureDevice(uniqueID: preferredID) {
            return dev
        }
        return AVCaptureDevice.default(for: .audio)
    }

    // MARK: - Microphone (AVCaptureSession → AAC in real-time)

    private func startMicrophoneCapture(in dir: URL) async throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard granted else { throw AudioRecorderError.microphoneUnavailable }
        } else if status != .authorized {
            throw AudioRecorderError.microphoneUnavailable
        }

        let micURL = dir.appendingPathComponent("mic.m4a")
        micAudioURL = micURL

        let session = AVCaptureSession()
        session.beginConfiguration()

        guard let device = Self.resolveMicrophone(preferredID: settings.microphoneDeviceID) else {
            throw AudioRecorderError.microphoneUnavailable
        }
        AppLogger.shared.info("Mic picked — id=\(device.uniqueID) name=\"\(device.localizedName)\" preferred=\(settings.microphoneDeviceID.isEmpty ? "<system default>" : settings.microphoneDeviceID)", tag: "AudioRecorder")
        let deviceInput = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(deviceInput) else {
            throw AudioRecorderError.setupFailed("Cannot add mic input")
        }
        session.addInput(deviceInput)

        let output = AVCaptureAudioDataOutput()
        guard session.canAddOutput(output) else {
            throw AudioRecorderError.setupFailed("Cannot add mic output")
        }
        session.addOutput(output)

        session.commitConfiguration()

        // Mono AAC @ 64kbps = ~28 MB/hour
        let writer = try AVAssetWriter(outputURL: micURL, fileType: .m4a)
        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 48000,
            AVEncoderBitRateKey: 64000
        ]
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        writerInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(writerInput) else {
            throw AudioRecorderError.setupFailed("Cannot add mic writer input")
        }
        writer.add(writerInput)
        micWriter = writer
        micInput = writerInput

        let handler = MicOutputHandler { [weak self] buffer in
            Task { @MainActor in self?.handleMicAudio(buffer) }
        }
        micDelegate = handler
        output.setSampleBufferDelegate(handler, queue: DispatchQueue(label: "meetnote.mic"))
        micDataOutput = output

        session.startRunning()
        captureSession = session
    }

    private func handleMicAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let writer = micWriter, let input = micInput,
              sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer) else { return }

        if !micWriterStarted {
            writer.startWriting()
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            micWriterStarted = true
        }

        if input.isReadyForMoreMediaData {
            input.append(sampleBuffer)
        }
    }

    // MARK: - Merging

    private func mergeAudioFiles() async throws -> RecordingResult {
        guard let dir = recordingDir else { throw AudioRecorderError.noAudioRecorded }
        let outputURL = dir.appendingPathComponent("meeting.m4a")

        let systemExists = systemAudioURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let micExists = micAudioURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let videoExists = videoURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false

        // Single source — just copy. Keep individual track files so downstream
        // code can still look at them (speaker-label pipeline treats a single
        // source as "Unknown").
        if systemExists && !micExists, let src = systemAudioURL {
            try? FileManager.default.removeItem(at: outputURL)
            try FileManager.default.copyItem(at: src, to: outputURL)
            let finalVideoURL = videoExists ? await muxOrFallback(audio: outputURL, dir: dir) : nil
            return RecordingResult(merged: outputURL, mic: nil, system: src, video: finalVideoURL)
        }
        if micExists && !systemExists, let src = micAudioURL {
            try? FileManager.default.removeItem(at: outputURL)
            try FileManager.default.copyItem(at: src, to: outputURL)
            let finalVideoURL = videoExists ? await muxOrFallback(audio: outputURL, dir: dir) : nil
            return RecordingResult(merged: outputURL, mic: src, system: nil, video: finalVideoURL)
        }

        guard systemExists || micExists else {
            throw AudioRecorderError.noAudioRecorded
        }

        // Two sources — merge as parallel tracks for the combined artifact,
        // but keep the individual files around for per-speaker transcription.
        let composition = AVMutableComposition()
        if let url = systemAudioURL, systemExists { try await addTrack(from: url, to: composition, mediaType: .audio) }
        if let url = micAudioURL, micExists { try await addTrack(from: url, to: composition, mediaType: .audio) }

        guard !composition.tracks.isEmpty else {
            throw AudioRecorderError.noAudioRecorded
        }

        guard let export = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw AudioRecorderError.exportFailed("Could not create export session")
        }

        export.outputURL = outputURL
        export.outputFileType = .m4a
        await export.export()

        if let error = export.error {
            throw AudioRecorderError.exportFailed(error.localizedDescription)
        }

        let finalVideoURL = videoExists ? await muxOrFallback(audio: outputURL, dir: dir) : nil

        let result = RecordingResult(
            merged: outputURL,
            mic: micExists ? micAudioURL : nil,
            system: systemExists ? systemAudioURL : nil,
            video: finalVideoURL
        )
        Self.logRecordingArtifactSizes(result)
        return result
    }

    private static func logRecordingArtifactSizes(_ r: RecordingResult) {
        func size(_ url: URL?) -> String {
            guard let url else { return "—" }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        AppLogger.shared.info("Recording artifacts — merged=\(size(r.merged)) mic=\(size(r.mic)) system=\(size(r.system)) video=\(size(r.video))", tag: "AudioRecorder")
    }

    /// Attempts to mux silent video + merged audio. If the export fails we
    /// keep the silent source rather than returning nil so the user still
    /// gets a video file — just without the audio track.
    private func muxOrFallback(audio: URL, dir: URL) async -> URL? {
        do {
            return try await muxVideoWithAudio(audio: audio, dir: dir)
        } catch {
            AppLogger.shared.warn("Mux failed, falling back to silent video: \(error.localizedDescription)", tag: "AudioRecorder")
            return videoURL
        }
    }

    /// Muxes the silent `video.mp4` with the merged audio into `meeting.mp4`
    /// using AVAssetExportSession's passthrough preset (no re-encode). The
    /// silent source is removed on success so only one kept artifact remains.
    private func muxVideoWithAudio(audio: URL, dir: URL) async throws -> URL {
        guard let silentVideo = videoURL,
              FileManager.default.fileExists(atPath: silentVideo.path) else {
            throw AudioRecorderError.exportFailed("Silent video missing")
        }

        let output = dir.appendingPathComponent("meeting.mp4")
        try? FileManager.default.removeItem(at: output)

        let composition = AVMutableComposition()
        try await addTrack(from: silentVideo, to: composition, mediaType: .video)
        try await addTrack(from: audio, to: composition, mediaType: .audio)

        guard let export = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw AudioRecorderError.exportFailed("Could not create mux export session")
        }
        export.outputURL = output
        export.outputFileType = .mp4
        await export.export()

        if let error = export.error {
            // Avoid orphaning a half-written meeting.mp4 — the fallback will
            // surface the silent video.mp4 instead.
            try? FileManager.default.removeItem(at: output)
            throw AudioRecorderError.exportFailed(error.localizedDescription)
        }

        try? FileManager.default.removeItem(at: silentVideo)
        return output
    }

    private func addTrack(
        from url: URL,
        to composition: AVMutableComposition,
        mediaType: AVMediaType
    ) async throws {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: mediaType)
        guard let sourceTrack = tracks.first else { return }
        let duration = try await asset.load(.duration)
        let compositionTrack = composition.addMutableTrack(
            withMediaType: mediaType,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        try compositionTrack?.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration),
            of: sourceTrack,
            at: .zero
        )
    }
}

// MARK: - SCStreamDelegate

extension AudioRecorder: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        AppLogger.shared.error("SCStream stopped with error: \(error)", tag: "AudioRecorder")
    }
}

// MARK: - SCStream Output Handlers

private final class SystemAudioOutput: NSObject, SCStreamOutput {
    let handler: (CMSampleBuffer) -> Void
    var screenOutputHolder: AnyObject?

    init(handler: @escaping (CMSampleBuffer) -> Void) {
        self.handler = handler
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio,
              sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer) else { return }
        handler(sampleBuffer)
    }
}

private final class ScreenNoOpOutput: NSObject, SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}
}

private final class VideoFrameOutput: NSObject, SCStreamOutput {
    let handler: (CMSampleBuffer) -> Void

    init(handler: @escaping (CMSampleBuffer) -> Void) {
        self.handler = handler
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // SCKit emits .screen buffers even when the display is idle, marked
        // as not-complete via the SCFrameStatus attachment. Feeding those to
        // AVAssetWriter wastes CPU and fills the timeline with dup frames.
        guard type == .screen,
              sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer),
              Self.isFrameComplete(sampleBuffer) else { return }
        handler(sampleBuffer)
    }

    private static func isFrameComplete(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw) else {
            return true
        }
        return status == .complete
    }
}

// MARK: - AVCaptureAudioDataOutputSampleBufferDelegate

private final class MicOutputHandler: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let handler: (CMSampleBuffer) -> Void

    init(handler: @escaping (CMSampleBuffer) -> Void) {
        self.handler = handler
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        handler(sampleBuffer)
    }
}

