import Foundation

/// A screenshot request's options.
struct SightScreenRequest: Equatable {
    enum Format: String { case png, jpeg }
    static let defaultScale = 0.5
    static let jpegQuality = 0.75
    var workspace: Int?
    var scale: Double
    var format: Format

    init(workspace: Int? = nil, scale: Double = defaultScale, format: Format = .png) {
        self.workspace = workspace; self.scale = scale; self.format = format
    }

    /// Nil scale or format take the defaults; a scale is kept within 0.05...1.0. An unknown format is an error.
    static func parse(_ message: [String: Any]) -> SightScreenRequest? {
        var request = SightScreenRequest()
        if let n = message["workspace"] as? Int { request.workspace = n }
        if let s = (message["scale"] as? NSNumber)?.doubleValue, s.isFinite { request.scale = min(1, max(0.05, s)) }
        if let f = message["format"] as? String {
            guard let format = Format(rawValue: f.lowercased() == "jpg" ? "jpeg" : f.lowercased()) else { return nil }
            request.format = format
        }
        return request
    }
}

struct SightScreen: Equatable {
    var data: Data
    var composited: Bool
    var width: Int
    var height: Int
}

struct SightError: Error, Equatable {
    var message: String
    static let locked = SightError(message: "locked")
    static let privateTile = SightError(message: "private tile")
    static let notFound = SightError(message: "not found")
    static let noText = SightError(message: "no text")
    static let privacyChanged = SightError(message: "a tile became private; try again")
}

/// Batch B P0-3: which of the scene's windows a front shot leaves out (see `ShellSight.isSystemWindow`).
enum SightWindowFilter {
    static func isSystem(className: String) -> Bool {
        ["UIRemoteKeyboardWindow", "UITextEffectsWindow", "UIEditingOverlayWindow"].contains { className.hasPrefix($0) }
    }
}
