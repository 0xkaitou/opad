import UIKit

/// Small ring-buffer log of multi-touch / trackpad events, written to `Documents/gesture-debug.log`
/// (newest 300 lines, no personal data). Lets us see which input signals iPadOS really forwards to the app.
@MainActor enum GestureDebugLog {
    private static var lines: [String] = []
    private static var lastSignature = ""
    private static var lastAt = Date.distantPast
    private static var flushPending = false
    private static let limit = 300

    /// Off by default: input-signal tracing is opt-in (`defaults write … debug.gestureLog -bool YES`).
    private static let enabled: Bool = UserDefaults.standard.bool(forKey: "debug.gestureLog")

    static func record(_ event: UIEvent) {
        guard enabled else { return }
        var parts = ["type=\(event.type.rawValue)", "sub=\(event.subtype.rawValue)"]
        if event.type == .touches {
            let touches = event.allTouches ?? []
            let types = Set(touches.map(\.type.rawValue)).sorted()
            let indirect = touches.contains { $0.type == .indirect || $0.type == .indirectPointer }
            guard touches.count >= 2 || indirect else { return }
            parts += ["touches=\(touches.count)", "touchTypes=\(types)", "phases=\(Set(touches.map(\.phase.rawValue)).sorted())"]
        } else if event.type == .scroll {
            parts += ["scroll"]
        } else { return }
        parts.append("guided=\(UIAccessibility.isGuidedAccessEnabled)")
        let signature = parts.joined(separator: " ")
        let now = Date()
        guard signature != lastSignature || now.timeIntervalSince(lastAt) > 0.5 else { return }
        lastSignature = signature; lastAt = now
        append(signature)
    }

    static func note(_ text: String) { guard enabled else { return }; append(text) }

    private static func append(_ text: String) {
        lines.append("\(ISO8601DateFormatter().string(from: Date())) \(text)")
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        guard !flushPending else { return }
        flushPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            flushPending = false
            guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("gesture-debug.log"), atomically: true, encoding: .utf8)
        }
    }
}
