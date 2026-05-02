import SwiftUI
import KeyboardShortcuts

struct MenuBarView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var showResetConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().background(Theme.Colors.border)
            mainContent
            Divider().background(Theme.Colors.border)
            footer
        }
        .background(Theme.Colors.backgroundGradient)
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: Theme.Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Theme.Colors.accentGradient)
                    .frame(width: 28, height: 28)
                Image(systemName: "waveform")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("MeetNote")
                    .font(Theme.Typography.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                StatusIndicator(state: appState.recordingState)
            }

            Spacer()

            if appState.settings.isConfigured {
                headerRecordButton
            }

            Button {
                appState.promptAndImportAudio()
            } label: {
                Image(systemName: "square.and.arrow.up.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(Theme.Colors.surfaceElevated)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Import audio file")

            Button {
                openWindow(id: "settings")
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(Theme.Colors.surfaceElevated)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(Theme.Spacing.lg)
    }

    @ViewBuilder
    private var headerRecordButton: some View {
        let isRecording = appState.recordingState == .recording
        let isProcessing = appState.recordingState == .processing

        Button {
            appState.toggleRecording()
        } label: {
            HStack(spacing: 6) {
                if isProcessing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .tint(.white)
                        .frame(width: 10, height: 10)
                } else if isRecording {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.white)
                        .frame(width: 9, height: 9)
                } else {
                    Circle()
                        .fill(Theme.Colors.recordingRed)
                        .frame(width: 9, height: 9)
                }
                Text(isRecording ? "Stop" : (isProcessing ? "Busy" : "Record"))
                    .font(Theme.Typography.captionEmphasized)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(headerRecordFill(isRecording: isRecording, isProcessing: isProcessing))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isProcessing)
        .opacity(isProcessing ? 0.6 : 1.0)
        .help(isRecording ? "Stop recording" : "Start recording")
    }

    private func headerRecordFill(isRecording: Bool, isProcessing: Bool) -> AnyShapeStyle {
        if isRecording { return AnyShapeStyle(Theme.Colors.recordingGradient) }
        if isProcessing { return AnyShapeStyle(Theme.Colors.surfaceElevated) }
        return AnyShapeStyle(Theme.Colors.accentGradient)
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContent: some View {
        VStack(spacing: Theme.Spacing.md) {
            if !appState.settings.isConfigured {
                setupBanner
            } else if case .error(let error) = appState.recordingState {
                errorBanner(error)
            } else if appState.recordingState == .recording {
                recordingView
            } else if appState.recordingState == .processing {
                processingView
            } else if appState.recordingState == .detecting {
                detectionView
            } else {
                idleView
            }

            if !appState.processingJobs.isEmpty {
                processingJobsSection
            }

            if !appState.recentMeetings.isEmpty {
                recentMeetingsSection
            }
        }
        .padding(Theme.Spacing.lg)
    }

    // MARK: - Processing Jobs (background)

    private var processingJobsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack {
                Text("Processing")
                    .font(Theme.Typography.captionEmphasized)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .textCase(.uppercase)
                Spacer()
            }

            VStack(spacing: 4) {
                ForEach(appState.processingJobs) { job in
                    processingJobRow(job)
                }
            }
        }
    }

    private func processingJobRow(_ job: ProcessingJob) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(iconBackground(for: job.status))
                    .frame(width: 24, height: 24)
                if job.status.isFailed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.Colors.recordingRed)
                } else if job.status.isQueued {
                    Image(systemName: "clock")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                        .tint(Theme.Colors.accent)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(job.meeting.title)
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                Text(job.status.label)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(statusColor(for: job.status))
                    .lineLimit(1)
            }

            Spacer()

            if job.status.isFailed {
                Button {
                    appState.retryProcessingJob(job.id)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(Theme.Colors.surfaceElevated)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Retry")
            }

            if job.status.isFailed || job.status.isQueued {
                Button {
                    appState.dismissProcessingJob(job.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(Theme.Colors.surfaceElevated)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(job.status.isQueued ? "Cancel" : "Dismiss")
            }
        }
        .padding(Theme.Spacing.sm)
        .background(Theme.Colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    // MARK: - States

    private var idleView: some View {
        VStack(spacing: Theme.Spacing.lg) {
            RecordButton(state: .idle) {
                appState.startRecording()
            }
            .padding(.top, Theme.Spacing.sm)

            VStack(spacing: Theme.Spacing.xs) {
                Text("No meeting detected")
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text("Join a Google Meet or start manually")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
            }

            if let shortcut = KeyboardShortcuts.getShortcut(for: .toggleRecording) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text("Shortcut:")
                        .foregroundStyle(Theme.Colors.textTertiary)
                    Text(shortcut.description)
                        .font(Theme.Typography.mono)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.Colors.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .font(Theme.Typography.caption)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.md)
    }

    private var detectionView: some View {
        GradientCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: "video.fill")
                        .foregroundStyle(.white)
                    Text("Google Meet detected")
                        .font(Theme.Typography.headline)
                        .foregroundStyle(.white)
                    Spacer()
                }

                if let url = appState.detectedMeetingURL {
                    Text(url)
                        .font(Theme.Typography.mono)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Button {
                    appState.startRecording()
                } label: {
                    HStack {
                        Image(systemName: "record.circle.fill")
                        Text("Start Recording")
                    }
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var recordingView: some View {
        VStack(spacing: Theme.Spacing.lg) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recording in progress")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                    Text(formatDuration(appState.recordingDuration))
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .monospacedDigit()
                }

                Spacer()

                RecordButton(state: .recording) {
                    appState.stopRecording()
                }
            }
            .cardStyle(padding: Theme.Spacing.lg)

            HStack(spacing: Theme.Spacing.md) {
                audioSourceIndicator(
                    icon: "mic.fill",
                    label: "Mic",
                    active: appState.settings.captureMicrophone
                )
                audioSourceIndicator(
                    icon: "speaker.wave.2.fill",
                    label: "System",
                    active: appState.settings.captureSystemAudio
                )
                if appState.settings.captureScreenVideo {
                    audioSourceIndicator(
                        icon: "video.fill",
                        label: "Screen",
                        active: true
                    )
                }
            }
        }
    }

    private func audioSourceIndicator(icon: String, label: String, active: Bool) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: icon)
                .font(.system(size: 10))
            Text(label)
                .font(Theme.Typography.captionEmphasized)
        }
        .foregroundStyle(active ? Theme.Colors.accent : Theme.Colors.textTertiary)
        .padding(.horizontal, Theme.Spacing.sm)
        .padding(.vertical, 6)
        .background(active ? Theme.Colors.accent.opacity(0.12) : Theme.Colors.surfaceElevated)
        .clipShape(Capsule())
    }

    private var processingView: some View {
        VStack(spacing: Theme.Spacing.md) {
            ZStack {
                Circle()
                    .fill(Theme.Colors.accentGradient)
                    .frame(width: 56, height: 56)
                    .blur(radius: 12)
                    .opacity(0.5)
                ProgressView()
                    .controlSize(.large)
                    .tint(Theme.Colors.accentGlow)
            }

            VStack(spacing: 4) {
                Text("Processing meeting")
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text(appState.processingStatus.isEmpty ? "Working…" : appState.processingStatus)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.md)
    }

    private func errorBanner(_ error: RecordingError) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Colors.recordingRed)
                Text(error.needsPermissionFlow ? "Permission required" : "Something went wrong")
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
                Button {
                    appState.dismissError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .buttonStyle(.plain)
            }
            Text(error.message)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if error.needsPermissionFlow {
                HStack(spacing: Theme.Spacing.sm) {
                    Button {
                        appState.openSettingsPane(for: error)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 10))
                            Text("Open Privacy Settings")
                        }
                        .font(Theme.Typography.bodyEmphasized)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Theme.Colors.accentGradient)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                    }
                    .buttonStyle(.plain)

                    Button {
                        appState.relaunch()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10))
                            Text("Quit & Relaunch")
                        }
                        .font(Theme.Typography.bodyEmphasized)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Theme.Colors.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                .stroke(Theme.Colors.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showResetConfirm = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise.circle")
                            .font(.system(size: 10))
                        Text("Still stuck? Reset permissions & relaunch")
                    }
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textSecondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .cardStyle()
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .stroke(Theme.Colors.recordingRed.opacity(0.4), lineWidth: 1)
        )
        .alert("Reset all permissions?", isPresented: $showResetConfirm) {
            Button("Cancel", role: .cancel) { }
            Button("Reset & Relaunch", role: .destructive) {
                appState.resetPermissionsAndRelaunch()
            }
        } message: {
            Text("Clears Screen Recording, Microphone, and Automation permissions for MeetNote, then relaunches. You'll need to grant them again on first use.")
        }
    }

    private var setupBanner: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(Theme.Colors.warning)
                Text("Setup required")
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
            }
            Text("Add your API keys and Obsidian vault path to get started.")
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Colors.textSecondary)

            Button {
                openWindow(id: "settings")
            } label: {
                Text("Open Settings")
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Theme.Colors.accentGradient)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            }
            .buttonStyle(.plain)
        }
        .cardStyle()
    }

    // MARK: - Recent Meetings

    private var recentMeetingsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack {
                Text("Recent")
                    .font(Theme.Typography.captionEmphasized)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .textCase(.uppercase)
                Spacer()
                Button {
                    openWindow(id: "history")
                } label: {
                    HStack(spacing: 2) {
                        Text("View all")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.accent)
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 4) {
                ForEach(appState.recentMeetings.prefix(3)) { meeting in
                    recentMeetingRow(meeting)
                }
            }
        }
    }

    private func recentMeetingRow(_ meeting: Meeting) -> some View {
        Button {
            if let url = meeting.obsidianFileURL {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: "doc.text.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.Colors.accent)
                    .frame(width: 24, height: 24)
                    .background(Theme.Colors.accent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.title)
                        .font(Theme.Typography.bodyEmphasized)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    Text("\(meeting.displayDate) • \(meeting.formattedDuration)")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }

                Spacer()

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.Colors.textTertiary)
            }
            .padding(Theme.Spacing.sm)
            .background(Theme.Colors.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Text("v1.0")
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Colors.textTertiary)
            Spacer()
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("Quit")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Theme.Spacing.lg)
        .padding(.vertical, Theme.Spacing.sm)
    }

    // MARK: - Helpers

    private func iconBackground(for status: JobStatus) -> Color {
        if status.isFailed { return Theme.Colors.recordingRed.opacity(0.15) }
        if status.isQueued { return Theme.Colors.surfaceElevated }
        return Theme.Colors.accent.opacity(0.12)
    }

    private func statusColor(for status: JobStatus) -> Color {
        if status.isFailed { return Theme.Colors.recordingRed }
        if status.isQueued { return Theme.Colors.textSecondary }
        return Theme.Colors.textTertiary
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        let seconds = Int(duration) % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
