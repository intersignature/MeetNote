import Foundation

enum VideoSamplingMode: String, CaseIterable, Identifiable {
    case fixedInterval
    case slideChange

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fixedInterval: return "Fixed interval"
        case .slideChange:   return "Slide-change detection"
        }
    }

    var helpText: String {
        switch self {
        case .fixedInterval:
            return "Sample one frame every N seconds. Predictable cost, but may capture duplicate slides."
        case .slideChange:
            return "Only capture frames when the screen changes meaningfully. Fewer frames, better focus."
        }
    }
}
