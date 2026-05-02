import SwiftUI

struct StatusIndicator: View {
    let state: RecordingState

    @State private var pulse = false

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .overlay(
                    Circle()
                        .stroke(dotColor, lineWidth: 2)
                        .scaleEffect(pulse && shouldPulse ? 2.0 : 1.0)
                        .opacity(pulse && shouldPulse ? 0 : 0.7)
                )
                .animation(
                    shouldPulse
                        ? .easeOut(duration: 1.2).repeatForever(autoreverses: false)
                        : .default,
                    value: pulse
                )

            Text(statusText)
                .font(Theme.Typography.captionEmphasized)
                .foregroundStyle(Theme.Colors.textSecondary)

            Spacer()
        }
        .onAppear { pulse = true }
    }

    private var shouldPulse: Bool {
        switch state {
        case .recording, .detecting, .processing: return true
        default: return false
        }
    }

    private var dotColor: Color {
        switch state {
        case .idle: return Theme.Colors.textTertiary
        case .detecting: return Theme.Colors.accent
        case .recording: return Theme.Colors.recordingRed
        case .processing: return Theme.Colors.warning
        case .error: return Theme.Colors.recordingRed
        }
    }

    private var statusText: String {
        switch state {
        case .idle: return "Ready"
        case .detecting: return "Meeting detected"
        case .recording: return "Recording"
        case .processing: return "Processing"
        case .error: return "Error"
        }
    }
}
