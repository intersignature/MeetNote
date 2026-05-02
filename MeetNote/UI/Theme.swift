import SwiftUI

enum Theme {
    // MARK: - Colors

    enum Colors {
        // Backgrounds
        static let background = Color(red: 0.04, green: 0.04, blue: 0.06)        // #0A0A0F
        static let surface = Color(red: 0.08, green: 0.08, blue: 0.11)           // #14141C
        static let surfaceElevated = Color(red: 0.11, green: 0.11, blue: 0.15)   // #1C1C26
        static let surfaceHover = Color(red: 0.14, green: 0.14, blue: 0.19)      // #242430

        // Borders & dividers
        static let border = Color.white.opacity(0.08)
        static let borderStrong = Color.white.opacity(0.14)

        // Text
        static let textPrimary = Color.white
        static let textSecondary = Color.white.opacity(0.64)
        static let textTertiary = Color.white.opacity(0.42)

        // Accents
        static let accent = Color(red: 0.54, green: 0.36, blue: 0.96)            // #8A5CF5
        static let accentGlow = Color(red: 0.62, green: 0.44, blue: 1.00)        // #9F71FF

        // Status
        static let recordingRed = Color(red: 0.96, green: 0.26, blue: 0.34)      // #F54257
        static let success = Color(red: 0.26, green: 0.84, blue: 0.56)           // #42D68F
        static let warning = Color(red: 0.98, green: 0.70, blue: 0.28)           // #FAB348

        // Gradients
        static let accentGradient = LinearGradient(
            colors: [
                Color(red: 0.54, green: 0.36, blue: 0.96),
                Color(red: 0.38, green: 0.55, blue: 0.98)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        static let recordingGradient = LinearGradient(
            colors: [
                Color(red: 0.96, green: 0.26, blue: 0.34),
                Color(red: 0.98, green: 0.44, blue: 0.52)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        static let backgroundGradient = LinearGradient(
            colors: [
                Color(red: 0.06, green: 0.06, blue: 0.09),
                Color(red: 0.03, green: 0.03, blue: 0.05)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // MARK: - Typography

    enum Typography {
        static let largeTitle = Font.system(size: 22, weight: .bold, design: .rounded)
        static let title = Font.system(size: 17, weight: .semibold, design: .rounded)
        static let headline = Font.system(size: 14, weight: .semibold, design: .default)
        static let body = Font.system(size: 13, weight: .regular, design: .default)
        static let bodyEmphasized = Font.system(size: 13, weight: .medium, design: .default)
        static let caption = Font.system(size: 11, weight: .regular, design: .default)
        static let captionEmphasized = Font.system(size: 11, weight: .semibold, design: .default)
        static let mono = Font.system(size: 11, weight: .regular, design: .monospaced)
    }

    // MARK: - Spacing

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    // MARK: - Radius

    enum Radius {
        static let sm: CGFloat = 6
        static let md: CGFloat = 10
        static let lg: CGFloat = 14
        static let xl: CGFloat = 20
    }
}

// MARK: - View Modifiers

struct CardStyle: ViewModifier {
    var padding: CGFloat = Theme.Spacing.md

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.Colors.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .stroke(Theme.Colors.border, lineWidth: 1)
            )
    }
}

extension View {
    func cardStyle(padding: CGFloat = Theme.Spacing.md) -> some View {
        modifier(CardStyle(padding: padding))
    }
}
