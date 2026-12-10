import Foundation

/// Style → Font: the monospace family and size step used by the shell chrome.
enum FontFamily: String, CaseIterable, Equatable {
    case jetBrainsMono = "jetbrains-mono"
    case systemMono = "system-mono"
    case menlo
    case courierNew = "courier-new"

    var title: String {
        switch self {
        case .jetBrainsMono: return "JetBrainsMono Nerd Font"
        case .systemMono: return "SF Mono (System)"
        case .menlo: return "Menlo"
        case .courierNew: return "Courier New"
        }
    }
    static func parse(_ raw: String?) -> FontFamily { raw.flatMap(FontFamily.init(rawValue:)) ?? .jetBrainsMono }
}

enum FontSizeStep {
    static let range = -2...4
    static let choices: [(delta: Int, title: String)] = [(-2, "Compact"), (-1, "Small"), (0, "Default"), (1, "Large"), (2, "Larger"), (4, "Largest")]
    static func clamp(_ delta: Int?) -> Int { min(max(delta ?? 0, range.lowerBound), range.upperBound) }
}

struct FontPreferences: Codable, Equatable {
    var family: String?
    var sizeDelta: Int?
}
