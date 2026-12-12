import Foundation

/// The bottom-right capture card is one card in three shapes: the preview of the last capture, the mode list (held
/// capture key), and the recording pill. Only the mode list takes the keyboard; the other two never steal typing.
enum CaptureCardShape: Equatable, Sendable {
    case hidden, preview, modes, recording

    /// The mode list wins (it was asked for just now), then a capture's preview, then the pill of a running recording.
    static func of(preview: Bool, picking: Bool, recording: Bool) -> CaptureCardShape {
        if picking { return .modes }
        if preview { return .preview }
        if recording { return .recording }
        return .hidden
    }
}

/// The ways to capture again, by their one-letter key. Window and Full are this screen; Scroll and Record run on the
/// connected host (`capture.hostCommand`), so they only appear when one is set.
enum CaptureMode: String, CaseIterable, Sendable {
    case window, full, long, screenRecord, scroll, record

    var key: String {
        switch self {
        case .window: return "W"
        case .full: return "F"
        case .long: return "L"
        case .screenRecord: return "S"
        case .scroll: return "H"
        case .record: return "R"
        }
    }

    var title: String {
        switch self {
        case .window: return "Focused Window"
        case .full: return "Full Workspace"
        case .long: return "Long Screenshot"
        case .screenRecord: return "Record Screen (⌘⇧5)"
        case .scroll: return "Scroll Capture (host)"
        case .record: return "Screen Record (host)"
        }
    }

    var short: String {
        switch self {
        case .window: return "Window"
        case .full: return "Full"
        case .long: return "Long"
        case .screenRecord: return "Record"
        case .scroll: return "Scroll"
        case .record: return "Record"
        }
    }

    var needsHost: Bool { self == .scroll || self == .record }

    /// The run action each mode performs; the same actions the palette and keys use.
    var action: String {
        switch self {
        case .window: return "capture-annotate"
        case .full: return "capture-workspace"
        case .long: return "capture-long"
        case .screenRecord: return ScreenRecorderPolicy.actionName
        case .scroll: return "capture-host-scroll"
        case .record: return Self.hostRecordAction
        }
    }

    /// Starts or stops a recording on the connected host.
    static let hostRecordAction = "capture-host-record"

    static func available(hostEnabled: Bool) -> [CaptureMode] {
        allCases.filter { hostEnabled || !$0.needsHost }
    }
}

/// The open mode list: a selection and the keys it answers. Anything else it swallows, so a stray key never reaches
/// the window behind while the list is up.
struct CaptureModePicker: Equatable, Sendable {
    enum Key: Equatable, Sendable { case up, down, enter, escape, letter(String), other }
    enum Outcome: Equatable, Sendable { case stay, run(CaptureMode), cancel }

    let modes: [CaptureMode]
    private(set) var selected = 0

    init(modes: [CaptureMode]) { self.modes = modes.isEmpty ? [.window] : modes }

    var current: CaptureMode { modes[selected] }

    mutating func press(_ key: Key) -> Outcome {
        switch key {
        case .up: selected = (selected + modes.count - 1) % modes.count; return .stay
        case .down: selected = (selected + 1) % modes.count; return .stay
        case .enter: return .run(current)
        case .escape: return .cancel
        case .letter(let letter):
            guard let mode = modes.first(where: { $0.key.caseInsensitiveCompare(letter) == .orderedSame }) else { return .stay }
            return .run(mode)
        case .other: return .stay
        }
    }

    mutating func select(_ mode: CaptureMode) {
        if let index = modes.firstIndex(of: mode) { selected = index }
    }
}

/// `capture.actions` orders and picks the preview's middle row; names it does not know, or that this capture or
/// config cannot do, are skipped. With no list every available action shows, in the built-in order.
enum CaptureActionList {
    static func resolve(configured: [String]?, available: [String]) -> [String] {
        guard let configured, !configured.isEmpty else { return available }
        var seen = Set<String>()
        let picked = configured
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { available.contains($0) && seen.insert($0).inserted }
        return picked.isEmpty ? available : picked
    }
}

/// The 2 pt countdown along the card's bottom edge: the share of the card's life still left.
enum CaptureCountdown {
    static func remaining(since start: Date, lifetime: TimeInterval, now: Date) -> Double {
        guard lifetime > 0 else { return 0 }
        return min(1, max(0, 1 - now.timeIntervalSince(start) / lifetime))
    }

    /// "0:07", "12:03" for the recording pill.
    static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// An opt-in look for the card, read from `capture-skin.json` in the app's Documents folder. Every field is optional;
/// anything missing or malformed keeps the Omarchy default (the theme's colors, a 2 pt accent border, square corners).
/// Colors are `#rrggbb` or `#rrggbbaa`.
struct CaptureSkin: Codable, Equatable, Sendable {
    static let fileName = "capture-skin.json"

    var background: String?
    var foreground: String?
    var muted: String?
    var accent: String?
    var border: String?
    var borderWidth: Double?
    var cornerRadius: Double?

    var width: Double { min(6, max(0, borderWidth ?? 2)) }
    var radius: Double { min(16, max(0, cornerRadius ?? 0)) }

    static func load(from documents: URL) -> CaptureSkin? {
        let url = documents.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url), data.count <= 16 * 1024 else { return nil }
        return try? JSONDecoder().decode(CaptureSkin.self, from: data)
    }

    /// Red, green, blue, alpha in 0...1, or nil for anything that is not a 6 or 8 digit hex color.
    static func rgba(_ hex: String?) -> (Double, Double, Double, Double)? {
        guard var text = hex?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8, text.allSatisfy(\.isHexDigit), let value = UInt64(text, radix: 16) else { return nil }
        let full = text.count == 6 ? value << 8 | 0xFF : value
        return (Double(full >> 24 & 0xFF) / 255, Double(full >> 16 & 0xFF) / 255, Double(full >> 8 & 0xFF) / 255, Double(full & 0xFF) / 255)
    }
}
