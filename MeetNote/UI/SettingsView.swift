import SwiftUI
import KeyboardShortcuts
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    @State private var openAIKeyField: String = ""
    @State private var anthropicKeyField: String = ""
    @State private var notionKeyField: String = ""
    @State private var showingOpenAIKey = false
    @State private var showingAnthropicKey = false
    @State private var showingNotionKey = false
    @State private var cacheSize: Int64 = 0
    @State private var showClearConfirm = false
    @State private var showResetPermissionsConfirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                headerSection
                apiKeysSection
                notesProviderSection
                transcriptionSection
                saveDestinationSection
                audioSection
                screenRecordingSection
                behaviorSection
                storageSection
                shortcutSection
                logsSection
                troubleshootingSection
            }
            .padding(Theme.Spacing.xl)
        }
        .background(Theme.Colors.backgroundGradient)
        .preferredColorScheme(.dark)
        .onAppear {
            openAIKeyField = appState.settings.openAIKey
            anthropicKeyField = appState.settings.anthropicKey
            notionKeyField = appState.settings.notionAPIKey
            refreshCacheSize()
            autoVerifyStoredKeys()
        }
        .onChange(of: openAIKeyField) { newValue in
            guard appState.openAIKeyValidation != .validating else { return }
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != appState.settings.openAIKey {
                appState.openAIKeyValidation = .idle
            }
        }
        .onChange(of: anthropicKeyField) { newValue in
            guard appState.anthropicKeyValidation != .validating else { return }
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != appState.settings.anthropicKey {
                appState.anthropicKeyValidation = .idle
            }
        }
        .alert("Clear audio cache?", isPresented: $showClearConfirm) {
            Button("Cancel", role: .cancel) { }
            Button("Clear", role: .destructive) {
                let removed = appState.clearAudioCache()
                refreshCacheSize()
                AppLogger.shared.info("Removed \(removed) audio folders from cache", tag: "Storage")
            }
        } message: {
            Text("This will delete all cached audio files not currently in use. Meeting notes in Obsidian are not affected.")
        }
        .alert("Reset all permissions?", isPresented: $showResetPermissionsConfirm) {
            Button("Cancel", role: .cancel) { }
            Button("Reset & Relaunch", role: .destructive) {
                appState.resetPermissionsAndRelaunch()
            }
        } message: {
            Text("Clears Screen Recording, Microphone, and Automation permissions for MeetNote, then relaunches. You'll be prompted to grant them again on first use. Helpful if the app keeps asking for permission even though it's granted.")
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text("Settings")
                .font(Theme.Typography.largeTitle)
                .foregroundStyle(Theme.Colors.textPrimary)
            Text("Configure API keys, audio sources, and note storage.")
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Colors.textSecondary)
        }
    }

    // MARK: - API Keys

    private var apiKeysSection: some View {
        SettingsSection(
            title: "API Keys",
            subtitle: "Stored securely in your macOS Keychain."
        ) {
            VStack(spacing: Theme.Spacing.md) {
                SecureFieldRow(
                    label: "OpenAI API Key",
                    hint: "Used for Whisper transcription (always required)",
                    text: $openAIKeyField,
                    isRevealed: $showingOpenAIKey,
                    validation: appState.openAIKeyValidation,
                    provider: .openAI,
                    onCommit: { saveAndVerifyOpenAIKey() }
                )

                SecureFieldRow(
                    label: "Anthropic API Key",
                    hint: appState.settings.notesProvider == .anthropic
                        ? "Used for meeting note generation with Claude"
                        : "Optional — only needed if using Claude for notes",
                    text: $anthropicKeyField,
                    isRevealed: $showingAnthropicKey,
                    validation: appState.anthropicKeyValidation,
                    provider: .anthropic,
                    onCommit: { saveAndVerifyAnthropicKey() }
                )
            }
        }
    }

    // MARK: - Notes Provider

    private var notesProviderSection: some View {
        SettingsSection(
            title: "Notes Generation",
            subtitle: "Choose which AI summarizes your meetings."
        ) {
            VStack(spacing: Theme.Spacing.md) {
                HStack {
                    Text("Provider")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Spacer()
                    Picker("Provider", selection: $appState.settings.notesProvider) {
                        ForEach(NotesProvider.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(Theme.Colors.accent)
                }

                Divider().background(Theme.Colors.border)

                HStack {
                    Text("Model")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Spacer()
                    switch appState.settings.notesProvider {
                    case .anthropic:
                        Picker("Model", selection: $appState.settings.claudeModel) {
                            Text("Claude Sonnet 4.5").tag("claude-sonnet-4-5")
                            Text("Claude Opus 4.5").tag("claude-opus-4-5")
                            Text("Claude Haiku 4.5").tag("claude-haiku-4-5")
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(Theme.Colors.accent)
                    case .openai:
                        Picker("Model", selection: $appState.settings.openAIChatModel) {
                            Text("GPT-5").tag("gpt-5")
                            Text("GPT-5 mini").tag("gpt-5-mini")
                            Text("GPT-5 nano").tag("gpt-5-nano")
                            Text("GPT-4.1").tag("gpt-4.1")
                            Text("GPT-4.1 mini").tag("gpt-4.1-mini")
                            Text("GPT-4o").tag("gpt-4o")
                            Text("GPT-4o mini").tag("gpt-4o-mini")
                            Text("GPT-4 Turbo").tag("gpt-4-turbo")
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(Theme.Colors.accent)
                    }
                }
            }
        }
    }

    // MARK: - Transcription

    private var transcriptionSection: some View {
        SettingsSection(
            title: "Transcription",
            subtitle: "Speech-to-text model for turning audio into transcripts."
        ) {
            VStack(spacing: Theme.Spacing.md) {
                HStack {
                    Text("Model")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Spacer()
                    Picker("Model", selection: $appState.settings.whisperModel) {
                        Text("Whisper 1 (legacy)").tag("whisper-1")
                        Text("GPT-4o Transcribe").tag("gpt-4o-transcribe")
                        Text("GPT-4o Mini Transcribe").tag("gpt-4o-mini-transcribe")
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(Theme.Colors.accent)
                }

                Divider().background(Theme.Colors.border)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Language")
                            .font(Theme.Typography.body)
                            .foregroundStyle(Theme.Colors.textSecondary)
                        Text("Force a language if auto-detect picks the wrong one.")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                    Spacer()
                    Picker("Language", selection: $appState.settings.transcriptLanguage) {
                        Text("Auto-detect").tag("auto")
                        Text("Thai").tag("th")
                        Text("English").tag("en")
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(Theme.Colors.accent)
                }
            }
        }
    }

    // MARK: - Save Destination

    private var saveDestinationSection: some View {
        SettingsSection(
            title: "Save Destination",
            subtitle: "Where meeting notes are saved after processing."
        ) {
            VStack(spacing: Theme.Spacing.md) {
                HStack {
                    Text("Destination")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Spacer()
                    Picker("Destination", selection: $appState.settings.saveDestination) {
                        ForEach(SaveDestination.allCases) { dest in
                            Text(dest.displayName).tag(dest)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(Theme.Colors.accent)
                }

                if appState.settings.saveDestination.savesToObsidian {
                    Divider().background(Theme.Colors.border)
                    obsidianFields
                }

                if appState.settings.saveDestination.savesToNotion {
                    Divider().background(Theme.Colors.border)
                    notionFields
                }
            }
        }
    }

    private var obsidianFields: some View {
        VStack(spacing: Theme.Spacing.md) {
            HStack(spacing: 6) {
                Image(systemName: "vault")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.Colors.accent)
                Text("Obsidian Vault")
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
            }

            HStack(spacing: Theme.Spacing.sm) {
                Text(appState.settings.obsidianVaultPath.isEmpty
                     ? "No vault selected"
                     : appState.settings.obsidianVaultPath)
                    .font(Theme.Typography.mono)
                    .foregroundStyle(appState.settings.obsidianVaultPath.isEmpty
                                     ? Theme.Colors.textTertiary
                                     : Theme.Colors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Spacing.md)
                    .padding(.vertical, 10)
                    .background(Theme.Colors.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))

                Button("Choose Vault…") { selectVault() }
                    .buttonStyle(PrimaryButtonStyle())
            }

            HStack {
                Text("Subfolder")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textSecondary)
                TextField("Meetings", text: $appState.settings.obsidianSubfolder)
                    .textFieldStyle(DarkTextFieldStyle())
                    .frame(maxWidth: 200)
                Spacer()
            }
        }
    }

    private var notionFields: some View {
        VStack(spacing: Theme.Spacing.md) {
            HStack(spacing: 6) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.Colors.accent)
                Text("Notion")
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Text("API Key")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Spacer()
                    Text("From notion.so/my-integrations")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }

                HStack(spacing: Theme.Spacing.sm) {
                    Group {
                        if showingNotionKey {
                            TextField("secret_…", text: $notionKeyField, onCommit: saveNotionKey)
                        } else {
                            SecureField("secret_…", text: $notionKeyField, onCommit: saveNotionKey)
                        }
                    }
                    .textFieldStyle(DarkTextFieldStyle())
                    .font(Theme.Typography.mono)

                    Button {
                        showingNotionKey.toggle()
                    } label: {
                        Image(systemName: showingNotionKey ? "eye.slash.fill" : "eye.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(Theme.Colors.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)

                    Button("Save", action: saveNotionKey)
                        .buttonStyle(PrimaryButtonStyle())
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Database ID")
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Text("32-char hex from the database page URL")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                Spacer()
                TextField("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", text: $appState.settings.notionDatabaseID)
                    .textFieldStyle(DarkTextFieldStyle())
                    .font(Theme.Typography.mono)
                    .frame(maxWidth: 260)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Setup:")
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(Theme.Colors.textSecondary)
                Text("1. notion.so/my-integrations → New integration → copy the key above")
                Text("2. Open your database → ··· → Connections → add your integration")
                Text("3. Copy the database ID from the URL: notion.so/…/[DATABASE_ID]?v=…")
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(Theme.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Audio

    private var audioSection: some View {
        SettingsSection(
            title: "Audio Sources",
            subtitle: "Choose what gets recorded."
        ) {
            VStack(spacing: Theme.Spacing.sm) {
                ToggleRow(
                    icon: "mic.fill",
                    title: "Microphone",
                    subtitle: "Captures your voice",
                    isOn: $appState.settings.captureMicrophone
                )

                if appState.settings.captureMicrophone {
                    microphonePickerRow
                }

                ToggleRow(
                    icon: "speaker.wave.2.fill",
                    title: "System Audio",
                    subtitle: "Captures remote participants (requires screen recording permission)",
                    isOn: $appState.settings.captureSystemAudio
                )
            }
        }
    }

    private var microphonePickerRow: some View {
        let mics = AudioRecorder.availableMicrophones()
        let selectedExists = mics.contains { $0.id == appState.settings.microphoneDeviceID }
        let selection = selectedExists ? appState.settings.microphoneDeviceID : ""

        return HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 28, height: 28)
                .background(Theme.Colors.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text("Input Device")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text(appState.recordingState.isActive
                     ? "Cannot change while recording"
                     : mics.isEmpty ? "No microphones detected" : "Used for voice capture")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
            }

            Spacer()

            Picker("Input Device", selection: Binding(
                get: { selection },
                set: { appState.settings.microphoneDeviceID = $0 }
            )) {
                Text("System Default").tag("")
                ForEach(mics) { mic in
                    Text(mic.name).tag(mic.id)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(Theme.Colors.accent)
            .disabled(mics.isEmpty || appState.recordingState.isActive)
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, 10)
        .background(Theme.Colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    // MARK: - Screen Recording

    /// Unified UI choice collapsing `captureScreenVideo` + `videoSamplingMode`
    /// into a single 3-way picker. Audio-only leaves the video writer off
    /// entirely; the two video modes both record at 5 fps and differ only in
    /// how frames are sampled for the notes model.
    private enum CaptureMode: String, CaseIterable, Identifiable {
        case audioOnly
        case videoFixed
        case videoSlideChange

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .audioOnly:         return "Audio only"
            case .videoFixed:        return "Video · fixed interval"
            case .videoSlideChange:  return "Video · slide-change"
            }
        }

        var helpText: String {
            switch self {
            case .audioOnly:
                return "Record microphone + system audio only. Fastest, cheapest, works with every notes model."
            case .videoFixed:
                return "Record the screen at 5 fps and send a screenshot at a fixed rate to the notes AI."
            case .videoSlideChange:
                return "Record the screen at 5 fps and only send a screenshot when the slide actually changes (best for slide-heavy meetings)."
            }
        }
    }

    private var captureModeBinding: Binding<CaptureMode> {
        Binding(
            get: {
                guard appState.settings.captureScreenVideo else { return .audioOnly }
                return appState.settings.videoSamplingMode == .fixedInterval
                    ? .videoFixed
                    : .videoSlideChange
            },
            set: { newMode in
                switch newMode {
                case .audioOnly:
                    appState.settings.captureScreenVideo = false
                case .videoFixed:
                    appState.settings.captureScreenVideo = true
                    appState.settings.videoSamplingMode = .fixedInterval
                case .videoSlideChange:
                    appState.settings.captureScreenVideo = true
                    appState.settings.videoSamplingMode = .slideChange
                }
            }
        )
    }

    private var screenRecordingSection: some View {
        let mode = captureModeBinding.wrappedValue
        return SettingsSection(
            title: "Capture Mode",
            subtitle: "Pick how much you want the app to capture. Video modes need a vision-capable notes model (Claude Sonnet 4.5 / GPT-4o family)."
        ) {
            VStack(spacing: Theme.Spacing.sm) {
                captureModeRow

                if mode != .audioOnly {
                    displayPickerRow
                }
                if mode == .videoFixed {
                    sampleIntervalRow
                }
                if mode != .audioOnly {
                    detailRow
                    ToggleRow(
                        icon: "film",
                        title: "Keep video file",
                        subtitle: "Keep the .mp4 (video + audio) after processing (~400 MB/hr @ 720p)",
                        isOn: $appState.settings.keepVideoFile
                    )
                }
            }
        }
    }

    /// Lists every active monitor so the user can pick which one to record.
    /// "Auto" = use the main display at recording start. The list is read once
    /// per render — SwiftUI reruns when `selectedDisplayID` changes.
    private var displayPickerRow: some View {
        let displays = AudioRecorder.availableDisplays()
        return HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "display")
                .font(.system(size: 13))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 28, height: 28)
                .background(Theme.Colors.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text("Display")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text(displays.count > 1
                     ? "Pick which monitor to record. Handy when you move between screens."
                     : "Only one display detected.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Picker("Display", selection: $appState.settings.selectedDisplayID) {
                Text("Auto (main)").tag(UInt32(0))
                ForEach(displays, id: \.id) { display in
                    Text(displayLabel(display)).tag(display.id)
                }
                // Keep the persisted selection visible even when that monitor
                // is currently unplugged — otherwise the Picker renders blank
                // and the user loses their choice on reconnect.
                let current = appState.settings.selectedDisplayID
                if current != 0, !displays.contains(where: { $0.id == current }) {
                    Text("Display \(current) (disconnected)").tag(current)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(Theme.Colors.accent)
            .disabled(displays.isEmpty)
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, 10)
        .background(Theme.Colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    private func displayLabel(_ display: AudioRecorder.DisplayOption) -> String {
        let base = display.isPrimary ? "\(display.name) (main)" : display.name
        return "\(base) — \(display.width)×\(display.height)"
    }

    private var captureModeRow: some View {
        let mode = captureModeBinding.wrappedValue
        return HStack(spacing: Theme.Spacing.md) {
            Image(systemName: mode == .audioOnly ? "waveform" : "rectangle.on.rectangle")
                .font(.system(size: 13))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 28, height: 28)
                .background(Theme.Colors.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text("Capture")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text(mode.helpText)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Picker("Capture", selection: captureModeBinding) {
                ForEach(CaptureMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(Theme.Colors.accent)
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, 10)
        .background(Theme.Colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    private var sampleIntervalRow: some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "clock")
                .font(.system(size: 13))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 28, height: 28)
                .background(Theme.Colors.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text("Sample interval")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text("Grab 1 screenshot every \(appState.settings.videoSampleIntervalSeconds)s — ~\(framesPerHour) frames/hr sent to the notes AI")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
            }

            Spacer()

            Stepper(
                value: $appState.settings.videoSampleIntervalSeconds,
                in: 5...120,
                step: 5
            ) {
                Text("\(appState.settings.videoSampleIntervalSeconds)s")
                    .font(Theme.Typography.mono)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(minWidth: 40, alignment: .trailing)
            }
            .labelsHidden()
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, 10)
        .background(Theme.Colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    private var framesPerHour: Int {
        let s = max(1, appState.settings.videoSampleIntervalSeconds)
        return 3600 / s
    }

    private var detailRow: some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "eye")
                .font(.system(size: 13))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 28, height: 28)
                .background(Theme.Colors.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text("Vision detail")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text("Low is cheaper & usually enough for slides. High reads fine print.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Picker("Vision detail", selection: $appState.settings.videoDetail) {
                Text("Low").tag("low")
                Text("High").tag("high")
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(Theme.Colors.accent)
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, 10)
        .background(Theme.Colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    // MARK: - Behavior

    private var behaviorSection: some View {
        SettingsSection(
            title: "Behavior",
            subtitle: nil
        ) {
            VStack(spacing: Theme.Spacing.sm) {
                ToggleRow(
                    icon: "antenna.radiowaves.left.and.right",
                    title: "Auto-detect Google Meet",
                    subtitle: "Poll browser tabs every 5 seconds",
                    isOn: $appState.settings.autoDetectEnabled
                )
                ToggleRow(
                    icon: "bolt.fill",
                    title: "Auto-start on detection",
                    subtitle: "Immediately start recording when Meet is found",
                    isOn: $appState.settings.autoStartOnDetect
                )
                ToggleRow(
                    icon: "externaldrive.fill",
                    title: "Keep audio files",
                    subtitle: "Don't delete audio after processing",
                    isOn: $appState.settings.keepAudioFiles
                )
            }
        }
    }

    // MARK: - Storage

    private var storageSection: some View {
        SettingsSection(
            title: "Storage",
            subtitle: "Cached audio files live in your temp folder."
        ) {
            VStack(spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.md) {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.Colors.accent)
                        .frame(width: 32, height: 32)
                        .background(Theme.Colors.accent.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Audio cache")
                            .font(Theme.Typography.bodyEmphasized)
                            .foregroundStyle(Theme.Colors.textPrimary)
                        Text(ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file))
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }

                    Spacer()

                    Button {
                        appState.openAudioCacheFolder()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 10))
                            Text("Open in Finder")
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())

                    Button("Clear") {
                        showClearConfirm = true
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(cacheSize == 0)
                    .opacity(cacheSize == 0 ? 0.5 : 1.0)
                }

                HStack {
                    Button("View Recording History") {
                        openHistoryWindow()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Spacer()
                    Button {
                        refreshCacheSize()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .frame(width: 28, height: 28)
                            .background(Theme.Colors.surfaceElevated)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Refresh cache size")
                }
            }
        }
    }

    // MARK: - Shortcut

    private var shortcutSection: some View {
        SettingsSection(
            title: "Global Shortcut",
            subtitle: "Toggle recording from anywhere."
        ) {
            HStack {
                Text("Start/Stop Recording")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
                KeyboardShortcuts.Recorder(for: .toggleRecording)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Logs

    private var logsSection: some View {
        SettingsSection(
            title: "Logs",
            subtitle: "Plain-text log of app activity and network requests. Daily rotation, kept 7 days."
        ) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(width: 32, height: 32)
                    .background(Theme.Colors.accent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Application logs")
                        .font(Theme.Typography.bodyEmphasized)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text(AppLogger.shared.logsDirectory.path)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Button("Open Today's Log") {
                    let url = AppLogger.shared.todayLogURL()
                    if !FileManager.default.fileExists(atPath: url.path) {
                        // No entries today yet — fall back to revealing the folder.
                        NSWorkspace.shared.open(AppLogger.shared.logsDirectory)
                    } else {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())

                Button("Reveal Folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([AppLogger.shared.logsDirectory])
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    // MARK: - Troubleshooting

    private var troubleshootingSection: some View {
        SettingsSection(
            title: "Troubleshooting",
            subtitle: "If recording keeps failing with a permission error."
        ) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: "arrow.counterclockwise.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.Colors.warning)
                    .frame(width: 32, height: 32)
                    .background(Theme.Colors.warning.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Reset Permissions")
                        .font(Theme.Typography.bodyEmphasized)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text("Clear TCC entries (Screen Recording, Microphone, Automation) for MeetNote and relaunch.")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Button("Reset & Relaunch") {
                    showResetPermissionsConfirm = true
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    // MARK: - Actions

    private func refreshCacheSize() {
        cacheSize = appState.audioCacheSize()
    }

    private func openHistoryWindow() {
        openWindow(id: "history")
    }

    private func saveAndVerifyOpenAIKey() {
        let key = openAIKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
        appState.settings.openAIKey = key
        runVerification(key: key, provider: .openAI) { appState.openAIKeyValidation = $0 }
    }

    private func saveAndVerifyAnthropicKey() {
        let key = anthropicKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
        appState.settings.anthropicKey = key
        runVerification(key: key, provider: .anthropic) { appState.anthropicKeyValidation = $0 }
    }

    private func saveNotionKey() {
        appState.settings.notionAPIKey = notionKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Kicks off background verification for any keys already saved. Runs at
    /// most once per app launch — state is cached on `AppState` so closing and
    /// reopening Settings doesn't trigger another round-trip.
    private func autoVerifyStoredKeys() {
        let openAI = openAIKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
        if !openAI.isEmpty, appState.openAIKeyValidation == .idle {
            runVerification(key: openAI, provider: .openAI) { appState.openAIKeyValidation = $0 }
        }
        let anthropic = anthropicKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
        if !anthropic.isEmpty, appState.anthropicKeyValidation == .idle {
            runVerification(key: anthropic, provider: .anthropic) { appState.anthropicKeyValidation = $0 }
        }
    }

    private func runVerification(
        key: String,
        provider: APIKeyValidator.Provider,
        setState: @escaping (KeyValidationState) -> Void
    ) {
        guard !key.isEmpty else {
            setState(.invalid("Key is empty."))
            return
        }
        setState(.validating)
        Task {
            let result = await APIKeyValidator.validate(key, provider: provider)
            await MainActor.run { setState(result.toState) }
        }
    }

    private func selectVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Vault"
        panel.message = "Choose your Obsidian vault folder"

        if panel.runModal() == .OK, let url = panel.url {
            appState.settings.obsidianVaultPath = url.path
        }
    }
}

// MARK: - Settings Section

private struct SettingsSection<Content: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Theme.Typography.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
            }
            content()
                .cardStyle(padding: Theme.Spacing.lg)
        }
    }
}

// MARK: - Toggle Row

private struct ToggleRow: View {
    let icon: String
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(isOn ? Theme.Colors.accent : Theme.Colors.textTertiary)
                .frame(width: 32, height: 32)
                .background(isOn ? Theme.Colors.accent.opacity(0.12) : Theme.Colors.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text(subtitle)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(Theme.Colors.accent)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Secure Field Row

private struct SecureFieldRow: View {
    let label: String
    let hint: String
    @Binding var text: String
    @Binding var isRevealed: Bool
    let validation: KeyValidationState
    let provider: APIKeyValidator.Provider
    let onCommit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text(label)
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
                Text(hint)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
            }

            HStack(spacing: Theme.Spacing.sm) {
                Group {
                    if isRevealed {
                        TextField("sk-…", text: $text, onCommit: onCommit)
                    } else {
                        SecureField("sk-…", text: $text, onCommit: onCommit)
                    }
                }
                .textFieldStyle(DarkTextFieldStyle())
                .font(Theme.Typography.mono)

                Button {
                    isRevealed.toggle()
                } label: {
                    Image(systemName: isRevealed ? "eye.slash.fill" : "eye.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(Theme.Colors.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Button {
                    onCommit()
                } label: {
                    HStack(spacing: 6) {
                        if case .validating = validation {
                            ProgressView().controlSize(.small)
                        }
                        Text(saveLabel)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(validation == .validating)
            }

            validationFeedback
        }
    }

    private var saveLabel: String {
        switch validation {
        case .validating: return "Verifying…"
        default: return "Save & Verify"
        }
    }

    @ViewBuilder
    private var validationFeedback: some View {
        switch validation {
        case .idle:
            EmptyView()
        case .validating:
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11))
                Text("Testing key with the API…")
                    .font(Theme.Typography.caption)
            }
            .foregroundStyle(Theme.Colors.textTertiary)
        case .valid(let info):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 11))
                    Text("Key verified")
                        .font(Theme.Typography.caption)
                }
                .foregroundStyle(Color.green)

                if let summary = Self.rateLimitSummary(info) {
                    Text(summary)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Link(destination: provider.usageDashboardURL) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 10))
                        Text("View usage & billing dashboard")
                            .font(Theme.Typography.caption)
                    }
                    .foregroundStyle(Theme.Colors.accent)
                }
                .buttonStyle(.plain)
            }
        case .invalid(let msg):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                Text(msg)
                    .font(Theme.Typography.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.Colors.recordingRed)
        }
    }

    /// Human-readable summary of rate-limit headers; nil when the response
    /// didn't include any (some listing endpoints don't).
    private static func rateLimitSummary(_ info: APIKeyValidator.RateLimitInfo) -> String? {
        guard !info.isEmpty else { return nil }

        var parts: [String] = []
        if let rem = info.tokensRemaining {
            if let lim = info.tokensLimit {
                parts.append("\(fmt(rem))/\(fmt(lim)) tokens")
            } else {
                parts.append("\(fmt(rem)) tokens left")
            }
        }
        if let rem = info.requestsRemaining {
            if let lim = info.requestsLimit {
                parts.append("\(fmt(rem))/\(fmt(lim)) requests")
            } else {
                parts.append("\(fmt(rem)) requests left")
            }
        }

        guard !parts.isEmpty else { return nil }
        var line = "Rate limit: " + parts.joined(separator: " · ")
        if let reset = info.resetLabel, !reset.isEmpty {
            line += " (resets in \(reset))"
        }
        return line
    }

    private static func fmt(_ n: Int) -> String {
        n.formatted(.number.grouping(.automatic))
    }
}

// MARK: - Custom Styles

struct DarkTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, 8)
            .background(Theme.Colors.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    .stroke(Theme.Colors.border, lineWidth: 1)
            )
            .foregroundStyle(Theme.Colors.textPrimary)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.bodyEmphasized)
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, 8)
            .background(Theme.Colors.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    .stroke(Theme.Colors.border, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.7 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.bodyEmphasized)
            .foregroundStyle(.white)
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, 8)
            .background(Theme.Colors.accentGradient)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .opacity(configuration.isPressed ? 0.8 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}
