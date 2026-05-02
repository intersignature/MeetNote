import SwiftUI

struct RecordButton: View {
    let state: RecordingState
    let action: () -> Void

    @State private var pulse = false

    var body: some View {
        Button(action: action) {
            ZStack {
                // Glow
                if state == .recording {
                    Circle()
                        .fill(Theme.Colors.recordingRed)
                        .frame(width: 64, height: 64)
                        .blur(radius: 16)
                        .opacity(pulse ? 0.6 : 0.3)
                }

                // Main circle
                Circle()
                    .fill(backgroundFill)
                    .frame(width: 56, height: 56)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .scaleEffect(pulse && state == .recording ? 1.06 : 1.0)

                // Icon
                icon
                    .foregroundStyle(.white)
                    .font(.system(size: 22, weight: .semibold))
            }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true), value: pulse)
        .onAppear { pulse = true }
    }

    @ViewBuilder
    private var icon: some View {
        switch state {
        case .idle, .detecting:
            Image(systemName: "record.circle")
        case .recording:
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.white)
                .frame(width: 16, height: 16)
        case .processing:
            ProgressView()
                .controlSize(.small)
                .tint(.white)
        case .error:
            Image(systemName: "exclamationmark")
        }
    }

    private var backgroundFill: AnyShapeStyle {
        switch state {
        case .idle:
            return AnyShapeStyle(Theme.Colors.surfaceElevated)
        case .detecting:
            return AnyShapeStyle(Theme.Colors.accentGradient)
        case .recording:
            return AnyShapeStyle(Theme.Colors.recordingGradient)
        case .processing:
            return AnyShapeStyle(Theme.Colors.accentGradient)
        case .error:
            return AnyShapeStyle(Color.orange)
        }
    }
}
