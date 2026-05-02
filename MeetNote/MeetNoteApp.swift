import SwiftUI
import KeyboardShortcuts

@main
struct MeetNoteApp: App {
    @StateObject private var appState = AppState.shared
    @Environment(\.openWindow) private var openWindow

    init() {
        KeyboardShortcuts.onKeyUp(for: .toggleRecording) {
            Task { @MainActor in
                AppState.shared.toggleRecording()
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(appState)
                .frame(width: 380)
        } label: {
            MenuBarIcon(state: appState.recordingState)
        }
        .menuBarExtraStyle(.window)

        Window("Settings", id: "settings") {
            SettingsView()
                .environmentObject(appState)
                .frame(minWidth: 520, minHeight: 560)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Recording History", id: "history") {
            HistoryView()
                .environmentObject(appState)
                .frame(minWidth: 560, minHeight: 480)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

// MARK: - Menu Bar Icon

struct MenuBarIcon: View {
    let state: RecordingState

    var body: some View {
        Group {
            switch state {
            case .idle:
                Image(systemName: "waveform.circle")
            case .detecting:
                Image(systemName: "waveform.circle.fill")
            case .recording:
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
            case .processing:
                Image(systemName: "gearshape.2.fill")
            case .error:
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Global Keyboard Shortcut

extension KeyboardShortcuts.Name {
    static let toggleRecording = Self(
        "toggleRecording",
        default: .init(.r, modifiers: [.control, .shift])
    )
}
