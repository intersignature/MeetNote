import SwiftUI

struct GradientCard<Content: View>: View {
    var gradient: LinearGradient = Theme.Colors.accentGradient
    var content: () -> Content

    var body: some View {
        content()
            .padding(Theme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(gradient)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
    }
}

struct GlowCircle: View {
    var color: Color
    var size: CGFloat
    var intensity: Double = 1.0

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .blur(radius: size * 0.6 * intensity)
            .opacity(0.5 * intensity)
    }
}
