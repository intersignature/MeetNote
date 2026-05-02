import SwiftUI
import AppKit

struct HistoryView: View {
    @EnvironmentObject private var appState: AppState
    @State private var meetingToDelete: Meeting?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().background(Theme.Colors.border)
            content
        }
        .background(Theme.Colors.backgroundGradient)
        .preferredColorScheme(.dark)
        .alert(
            "Delete recording?",
            isPresented: Binding(
                get: { meetingToDelete != nil },
                set: { if !$0 { meetingToDelete = nil } }
            ),
            presenting: meetingToDelete
        ) { meeting in
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                appState.deleteMeeting(meeting)
                meetingToDelete = nil
            }
        } message: { meeting in
            Text("Removes \"\(meeting.title)\" from history and deletes its audio and video files. The Obsidian note is not affected.")
        }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 32, height: 32)
                .background(Theme.Colors.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text("Recording History")
                    .font(Theme.Typography.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text("\(appState.recentMeetings.count) meeting\(appState.recentMeetings.count == 1 ? "" : "s") saved")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Colors.textTertiary)
            }

            Spacer()

            Button {
                appState.promptAndImportAudio()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.up.fill")
                        .font(.system(size: 11))
                    Text("Import Audio")
                }
                .font(Theme.Typography.bodyEmphasized)
                .foregroundStyle(.white)
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.vertical, 8)
                .background(Theme.Colors.accentGradient)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            }
            .buttonStyle(.plain)
        }
        .padding(Theme.Spacing.lg)
    }

    @ViewBuilder
    private var content: some View {
        if appState.recentMeetings.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(spacing: Theme.Spacing.sm) {
                    ForEach(appState.recentMeetings) { meeting in
                        historyRow(meeting)
                    }
                }
                .padding(Theme.Spacing.lg)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Spacing.md) {
            Image(systemName: "tray")
                .font(.system(size: 36))
                .foregroundStyle(Theme.Colors.textTertiary)
            Text("No recordings yet")
                .font(Theme.Typography.headline)
                .foregroundStyle(Theme.Colors.textPrimary)
            Text("Your completed meetings will appear here.")
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Colors.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.Spacing.xl)
    }

    private func historyRow(_ meeting: Meeting) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "doc.text.fill")
                .font(.system(size: 14))
                .foregroundStyle(Theme.Colors.accent)
                .frame(width: 36, height: 36)
                .background(Theme.Colors.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title)
                    .font(Theme.Typography.bodyEmphasized)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(meeting.displayDate)
                    Text("•")
                    Text(meeting.formattedDuration)
                    // When audio and video point to the same file (imported
                    // video), show only the "video" badge so the user doesn't
                    // see a redundant "audio" label pointing at the same file.
                    let showAudio = appState.audioFileExists(meeting)
                        && meeting.audioFileURL != meeting.videoFileURL
                    if showAudio {
                        Text("•")
                        Label("audio", systemImage: "waveform")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(Theme.Colors.accent)
                    }
                    if appState.videoFileExists(meeting) {
                        Text("•")
                        Label("video", systemImage: "video.fill")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(Theme.Colors.accent)
                    }
                }
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.Colors.textTertiary)
            }

            Spacer()

            rowActions(meeting)
        }
        .padding(Theme.Spacing.md)
        .background(Theme.Colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
    }

    @ViewBuilder
    private func rowActions(_ meeting: Meeting) -> some View {
        HStack(spacing: 6) {
            if let noteURL = meeting.obsidianFileURL {
                iconButton(system: "note.text", help: "Open note in Obsidian") {
                    let target = ObsidianService.deeplink(
                        for: noteURL,
                        vaultPath: appState.settings.obsidianVaultPath
                    ) ?? noteURL
                    NSWorkspace.shared.open(target)
                }
                iconButton(system: "folder", help: "Reveal note in Finder") {
                    appState.revealInFinder(noteURL)
                }
            }
            if appState.audioFileExists(meeting),
               let audioURL = meeting.audioFileURL,
               meeting.audioFileURL != meeting.videoFileURL {
                iconButton(system: "waveform.circle", help: "Reveal audio in Finder") {
                    appState.revealInFinder(audioURL)
                }
            }
            if appState.videoFileExists(meeting), let videoURL = meeting.videoFileURL {
                iconButton(system: "play.rectangle.fill", help: "Open video") {
                    NSWorkspace.shared.open(videoURL)
                }
                iconButton(system: "video.circle", help: "Reveal video in Finder") {
                    appState.revealInFinder(videoURL)
                }
            }
            iconButton(system: "trash", help: "Delete", tint: Theme.Colors.recordingRed) {
                meetingToDelete = meeting
            }
        }
    }

    private func iconButton(
        system: String,
        help: String,
        tint: Color = Theme.Colors.textSecondary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(Theme.Colors.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
