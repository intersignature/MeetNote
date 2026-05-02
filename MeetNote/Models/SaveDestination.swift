import Foundation

enum SaveDestination: String, CaseIterable, Identifiable {
    case obsidian = "obsidian"
    case notion = "notion"
    case both = "both"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .obsidian: return "Obsidian"
        case .notion:   return "Notion"
        case .both:     return "Obsidian & Notion"
        }
    }

    var savesToObsidian: Bool { self != .notion }
    var savesToNotion: Bool   { self != .obsidian }
}
