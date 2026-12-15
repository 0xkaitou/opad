import CoreGraphics
import Foundation

// MARK: - MogCap UI Style (Omarchy Theme-Aware Default + Optional MogNet Pixel Mode)

/// Visual chrome style for OPad's native MogCap surfaces (capture menu, recording controls,
/// corner preview card, and AI Note review layer).
///
/// - `.omarchy`: **Default** (Astra 6.3 Omarchy Theme-Aware UI). Automatically adapts to OPad's active
///   Omarchy theme across all 24 stock themes (dark & light) with WCAG contrast nudging.
/// - `.mognet`: Optional cozy pixel-art MogNet stationery style (warm parchment `#fbf7ef`, soft mint
///   `#deeedf`, forest green `#1d6a3c`, dark ink `#1e2230`, sage rim `#405f54`), switchable via Settings,
///   Omarchy Menu, or `opad-ctl settings mogCapStyle=mognet`.
enum MogCapStyle: String, CaseIterable, Codable, Equatable, Sendable {
    case omarchy
    case mognet

    static let preferenceKey = "mogcap.style"
    static let defaultStyle: MogCapStyle = .omarchy

    var label: String {
        switch self {
        case .omarchy: return "Omarchy"
        case .mognet: return "MogNet"
        }
    }

    var title: String {
        switch self {
        case .omarchy: return "Omarchy (Theme)"
        case .mognet: return "MogNet (Pixel)"
        }
    }

    var toggled: MogCapStyle {
        self == .omarchy ? .mognet : .omarchy
    }

    /// Parses canonical style names and friendly agent aliases (`omarchy`, `theme`, `default`, `mognet`, `pixel`, `cozy`).
    static func parse(_ raw: String) -> MogCapStyle? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "omarchy", "theme", "default", "omarchy-theme":
            return .omarchy
        case "mognet", "pixel", "cozy", "mognet-pixel":
            return .mognet
        default:
            return nil
        }
    }

    static func stored(in defaults: UserDefaults = .standard) -> MogCapStyle {
        guard let raw = defaults.string(forKey: preferenceKey),
              let parsed = MogCapStyle(rawValue: raw) else {
            return defaultStyle
        }
        return parsed
    }

    static func save(_ style: MogCapStyle, in defaults: UserDefaults = .standard) {
        defaults.set(style.rawValue, forKey: preferenceKey)
    }
}

/// All 3 switchable cozy pixel MogNet stationery palettes (matching Omarchy Linux `mogcap_skins.py`).
enum MogCapMogNetPalette: String, CaseIterable, Codable, Equatable, Sendable {
    case pistachio
    case post
    case ivalice

    static let preferenceKey = "mogcap.mognetPalette"
    static let defaultPalette: MogCapMogNetPalette = .pistachio

    var shortCode: String {
        switch self {
        case .pistachio: return "pi"
        case .post: return "po"
        case .ivalice: return "iv"
        }
    }

    var title: String {
        switch self {
        case .pistachio: return "Pistachio"
        case .post: return "Post"
        case .ivalice: return "Ivalice"
        }
    }

    var subtitle: String {
        switch self {
        case .pistachio: return "Warm paper, mint bands, forest green"
        case .post: return "Ivory, airmail sky, crimson accent"
        case .ivalice: return "Parchment, cream bands, terracotta"
        }
    }

    static func parse(_ raw: String) -> MogCapMogNetPalette? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pistachio", "pi", "default":
            return .pistachio
        case "post", "po":
            return .post
        case "ivalice", "iv":
            return .ivalice
        default:
            return nil
        }
    }

    static func stored(in defaults: UserDefaults = .standard) -> MogCapMogNetPalette {
        guard let raw = defaults.string(forKey: preferenceKey),
              let parsed = parse(raw) else {
            return defaultPalette
        }
        return parsed
    }

    static func save(_ palette: MogCapMogNetPalette, in defaults: UserDefaults = .standard) {
        defaults.set(palette.rawValue, forKey: preferenceKey)
    }
}

/// Pure RGB triple (0...1 channels) with WCAG relative luminance, contrast ratio, and linear mixing.
struct MogCapRGB: Equatable, Hashable, Sendable {
    let r: Double
    let g: Double
    let b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = max(0, min(1, r))
        self.g = max(0, min(1, g))
        self.b = max(0, min(1, b))
    }

    init(hex24 value: UInt32) {
        self.init(
            r: Double((value >> 16) & 0xFF) / 255.0,
            g: Double((value >> 8) & 0xFF) / 255.0,
            b: Double(value & 0xFF) / 255.0
        )
    }

    init(hex: String) {
        let stripped = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt32(stripped, radix: 16) ?? 0
        self.init(hex24: value)
    }

    var hexString: String {
        let ri = Int((r * 255.0).rounded())
        let gi = Int((g * 255.0).rounded())
        let bi = Int((b * 255.0).rounded())
        return String(format: "#%02x%02x%02x", ri, gi, bi)
    }

    /// sRGB relative luminance (WCAG 2.1, matching Astra 6.3 `lum(c)`).
    var luminance: Double {
        func linear(_ x: Double) -> Double {
            x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    func contrastRatio(against other: MogCapRGB) -> Double {
        let l1 = luminance + 0.05
        let l2 = other.luminance + 0.05
        return max(l1 / l2, l2 / l1)
    }

    func mixed(toward other: MogCapRGB, fraction: Double) -> MogCapRGB {
        let t = max(0, min(1, fraction))
        return MogCapRGB(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t
        )
    }

    /// Nudges `self` toward `anchor` in 2% steps until WCAG contrast against `base` meets `minimumRatio`
    /// (matching Astra 6.3 `legible(color, base, alt, ratio)`).
    func legible(on base: MogCapRGB, anchor: MogCapRGB, minimumRatio: Double = 4.6) -> MogCapRGB {
        for step in stride(from: 0, through: 100, by: 2) {
            let candidate = mixed(toward: anchor, fraction: Double(step) / 100.0)
            if candidate.contrastRatio(against: base) >= minimumRatio {
                return candidate
            }
        }
        return anchor
    }

    static let white = MogCapRGB(r: 1, g: 1, b: 1)
    static let black = MogCapRGB(r: 0, g: 0, b: 0)
}

/// Complete resolved semantic chrome palette for MogCap in either `.omarchy` (Astra 6.3 theme-aware)
/// or `.mognet` (Astra v3 cozy pixel stationery) mode. Pure Swift in `Core/` for deterministic WCAG testing.
struct MogCapResolvedThemePalette: Equatable, Sendable {
    let style: MogCapStyle
    let isLight: Bool

    /// Primary card/frame/bar background (`--bg` in Astra 6.3, `--paper` in MogNet).
    let bg: MogCapRGB
    /// Subtle recessed control fill (`--normal` = 4% mix in Astra 6.3, `--band` in MogNet).
    let normal: MogCapRGB
    /// Hover surface fill (`--hover` = 8% mix in Astra 6.3).
    let hover: MogCapRGB
    /// Active tab / selected option / pressed tool fill (`--sel` = 18% mix in Astra 6.3, `--band` in MogNet).
    let sel: MogCapRGB
    /// 1pt inner hairline divider (`--line` = 14% mix in Astra 6.3).
    let line: MogCapRGB
    /// 1pt inner button/keycap border (`--edge` = 40% mix in Astra 6.3, `--ink` in MogNet).
    let edge: MogCapRGB
    /// 2pt outer frame border (`--border` = theme accent in Astra 6.3, `--ink` in MogNet).
    let border: MogCapRGB
    /// Optional outer double-bevel rim (`--rim` `#405f54` in MogNet; nil in crisp Omarchy mode).
    let outerRim: MogCapRGB?

    /// Standard body text (`--fg`).
    let fg: MogCapRGB
    /// High-contrast headings / numerals (`--bfg`).
    let bfg: MogCapRGB
    /// Legible muted secondary text (`--soft`, >= 5.6:1 on `bg`).
    let soft: MogCapRGB
    /// Legible primary accent (`--hi`, >= 5.2:1 on `bg`; also solid fill for primary buttons).
    let hi: MogCapRGB
    /// Raw theme accent for active border/tab bar underlines (`--accent`).
    let accent: MogCapRGB
    /// Foreground text painted on top of solid `hi` primary buttons (`bg` in Omarchy, `#fbf7ef` in MogNet).
    let onPrimary: MogCapRGB
    /// Legible bright foreground on `sel` background (`--strong`, >= 4.6:1).
    let strong: MogCapRGB
    /// Legible accent on `sel` background (`--focus`, >= 4.6:1).
    let focus: MogCapRGB
    /// Legible warning/recording red on `bg` (`--warn`, >= 5.2:1).
    let warn: MogCapRGB
    /// Legible warning/recording red on `sel` (`--hot`, >= 4.6:1).
    let hot: MogCapRGB
    /// Legible green on `bg` (`--good`, >= 4.6:1).
    let good: MogCapRGB
    /// Scrubber playhead bar (`bfg` in Astra 6.3 Omarchy, `#ffc355` warm gold in MogNet).
    let playhead: MogCapRGB

    var isMogNet: Bool { style == .mognet }

    /// Resolves Astra 6.3's Omarchy Theme-Aware palette directly from an `OmarchyPalette` (`colors.toml`).
    static func omarchy(from palette: OmarchyPalette) -> MogCapResolvedThemePalette {
        let bg = MogCapRGB(hex24: palette.values["background"] ?? 0x1a1b26)
        let fg = MogCapRGB(hex24: palette.values["foreground"] ?? 0xa9b1d6)
        let bfg = MogCapRGB(hex24: palette.values["bright_foreground"] ?? palette.values["foreground"] ?? 0xc0caf5)
        let dfg = MogCapRGB(hex24: palette.values["dark_foreground"] ?? palette.values["muted"] ?? 0x565f89)
        let accent = MogCapRGB(hex24: palette.values["accent"] ?? 0x7aa2f7)
        let border = MogCapRGB(hex24: palette.values["border"] ?? palette.values["accent"] ?? 0x7aa2f7)
        let red = MogCapRGB(hex24: palette.values["red"] ?? 0xf7768e)
        let green = MogCapRGB(hex24: palette.values["green"] ?? 0x9ece6a)

        let normal = bg.mixed(toward: fg, fraction: 0.04)
        let hover = bg.mixed(toward: fg, fraction: 0.08)
        let line = bg.mixed(toward: fg, fraction: 0.14)
        let sel = bg.mixed(toward: fg, fraction: 0.18)
        let edge = bg.mixed(toward: fg, fraction: 0.40)

        let isLight = bg.luminance > 0.22
        let alt: MogCapRGB = isLight ? .black : .white

        let soft = dfg.legible(on: bg, anchor: alt, minimumRatio: 5.6)
        let hi = accent.legible(on: bg, anchor: alt, minimumRatio: 5.2)
        let strong = bfg.legible(on: sel, anchor: alt, minimumRatio: 4.6)
        let focus = accent.legible(on: sel, anchor: alt, minimumRatio: 4.6)
        let warn = red.legible(on: bg, anchor: alt, minimumRatio: 5.2)
        let hot = red.legible(on: sel, anchor: alt, minimumRatio: 4.6)
        let good = green.legible(on: bg, anchor: alt, minimumRatio: 4.6)
        let readableBfg = bfg.legible(on: bg, anchor: alt, minimumRatio: 7.0)

        return MogCapResolvedThemePalette(
            style: .omarchy,
            isLight: isLight,
            bg: bg,
            normal: normal,
            hover: hover,
            sel: sel,
            line: line,
            edge: edge,
            border: border,
            outerRim: nil,
            fg: fg,
            bfg: readableBfg,
            soft: soft,
            hi: hi,
            accent: accent,
            onPrimary: bg,
            strong: strong,
            focus: focus,
            warn: warn,
            hot: hot,
            good: good,
            playhead: readableBfg
        )
    }

    /// Exact Omarchy Linux `mogcap_skins.py` cozy pixel MogNet stationery palettes (`pistachio`, `post`, `ivalice`).
    static func mognet(palette variant: MogCapMogNetPalette = .pistachio) -> MogCapResolvedThemePalette {
        let paper: MogCapRGB
        let band: MogCapRGB
        let ink: MogCapRGB
        let mute: MogCapRGB
        let rule: MogCapRGB
        let acc: MogCapRGB
        let rim: MogCapRGB
        let onPrimary: MogCapRGB
        let recRed = MogCapRGB(hex: "#c3311f")
        let gold = MogCapRGB(hex: "#ffc355")

        switch variant {
        case .pistachio:
            paper = MogCapRGB(hex: "#fbf7ef")
            band = MogCapRGB(hex: "#deeedf")
            ink = MogCapRGB(hex: "#1e2230")
            mute = MogCapRGB(hex: "#5b5d66")
            rule = MogCapRGB(hex: "#d8d0be")
            acc = MogCapRGB(hex: "#1d6a3c")
            rim = MogCapRGB(hex: "#405f54")
            onPrimary = paper
        case .post:
            paper = MogCapRGB(hex: "#fffaf0")
            band = MogCapRGB(hex: "#e2f1fb")
            ink = MogCapRGB(hex: "#1e2a52")
            mute = MogCapRGB(hex: "#5d6b92")
            rule = MogCapRGB(hex: "#d3deee")
            acc = MogCapRGB(hex: "#d8402e")
            rim = MogCapRGB(hex: "#27356b")
            onPrimary = MogCapRGB(hex: "#ffffff")
        case .ivalice:
            paper = MogCapRGB(hex: "#e9dbb4")
            band = MogCapRGB(hex: "#f8efd0")
            ink = MogCapRGB(hex: "#2a1a10")
            mute = MogCapRGB(hex: "#735a3a")
            rule = MogCapRGB(hex: "#c9b382")
            acc = MogCapRGB(hex: "#9c3420")
            rim = MogCapRGB(hex: "#4a3224")
            onPrimary = MogCapRGB(hex: "#f8ecc8")
        }

        let soft = mute.legible(on: paper, anchor: ink, minimumRatio: 5.2)
        let hi = acc.legible(on: paper, anchor: ink, minimumRatio: 4.8)
        let warn = recRed.legible(on: paper, anchor: ink, minimumRatio: 4.8)
        let good = (variant == .pistachio ? acc : MogCapRGB(hex: "#1d6a3c")).legible(on: paper, anchor: ink, minimumRatio: 4.6)

        return MogCapResolvedThemePalette(
            style: .mognet,
            isLight: true,
            bg: paper,
            normal: band,
            hover: band.mixed(toward: rim, fraction: 0.14),
            sel: band,
            line: rule,
            edge: ink,
            border: ink,
            outerRim: rim,
            fg: ink,
            bfg: ink,
            soft: soft,
            hi: hi,
            accent: acc,
            onPrimary: onPrimary,
            strong: ink,
            focus: hi,
            warn: warn,
            hot: warn,
            good: good,
            playhead: gold
        )
    }

    static let mognet: MogCapResolvedThemePalette = mognet(palette: .pistachio)

    static func resolve(
        style: MogCapStyle,
        palette: OmarchyPalette,
        mogNetPalette: MogCapMogNetPalette = .pistachio
    ) -> MogCapResolvedThemePalette {
        switch style {
        case .omarchy:
            return omarchy(from: palette)
        case .mognet:
            return mognet(palette: mogNetPalette)
        }
    }
}

// MARK: - MogCap Quick Capture Memory & Unified Hold Menu

/// Top-level capture kind remembered between MogCap invocations.
enum MogCapCaptureKind: String, CaseIterable, Codable, Equatable, Sendable {
    case shot
    case record

    var label: String {
        switch self {
        case .shot: return "Shot"
        case .record: return "Record"
        }
    }
}

/// Target scope remembered for MogCap screenshots and recordings.
enum MogCapCaptureTarget: String, CaseIterable, Codable, Equatable, Sendable {
    case currentTile
    case fullDesktop
    case region
    case longScroll

    var key: String {
        switch self {
        case .currentTile: return "W"
        case .fullDesktop: return "F"
        case .region: return "D"
        case .longScroll: return "L"
        }
    }

    var label: String {
        switch self {
        case .currentTile: return "Tile"
        case .fullDesktop: return "Desktop"
        case .region: return "Region"
        case .longScroll: return "Scroll"
        }
    }

    var title: String {
        switch self {
        case .currentTile: return "Focused Tile"
        case .fullDesktop: return "Full Workspace"
        case .region: return "Drag Region"
        case .longScroll: return "Scroll Capture"
        }
    }

    var supportsRecording: Bool {
        self != .longScroll
    }

    static func targets(for kind: MogCapCaptureKind) -> [MogCapCaptureTarget] {
        switch kind {
        case .shot: return [.currentTile, .fullDesktop, .region, .longScroll]
        case .record: return [.currentTile, .fullDesktop, .region]
        }
    }
}

/// Remembers Boss's last chosen Shot|Record mode, target scope, and audio toggles across captures.
struct MogCapQuickCaptureMemory: Codable, Equatable, Sendable {
    static let storageKey = "mogcap.quickCaptureMemory"

    var kind: MogCapCaptureKind
    var target: MogCapCaptureTarget
    var recordMic: Bool
    var recordSystemAudio: Bool

    init(
        kind: MogCapCaptureKind = .shot,
        target: MogCapCaptureTarget = .currentTile,
        recordMic: Bool = false,
        recordSystemAudio: Bool = false
    ) {
        self.kind = kind
        self.target = kind == .record && !target.supportsRecording ? .currentTile : target
        self.recordMic = recordMic
        self.recordSystemAudio = recordSystemAudio
    }

    enum CodingKeys: String, CodingKey {
        case kind, target, recordMic, recordSystemAudio
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let k = (try? c.decode(MogCapCaptureKind.self, forKey: .kind)) ?? .shot
        let t = (try? c.decode(MogCapCaptureTarget.self, forKey: .target)) ?? .currentTile
        self.kind = k
        self.target = k == .record && !t.supportsRecording ? .currentTile : t
        self.recordMic = (try? c.decode(Bool.self, forKey: .recordMic)) ?? false
        self.recordSystemAudio = (try? c.decode(Bool.self, forKey: .recordSystemAudio)) ?? false
    }

    /// Maps the remembered capture choice to OPad's WindowManager action identifier.
    var actionName: String {
        switch kind {
        case .record:
            return ScreenRecorderPolicy.actionName
        case .shot:
            switch target {
            case .currentTile: return "capture-annotate"
            case .fullDesktop: return "capture-workspace"
            case .region: return "capture-region"
            case .longScroll: return "capture-long"
            }
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> MogCapQuickCaptureMemory {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(MogCapQuickCaptureMemory.self, from: data) else {
            return MogCapQuickCaptureMemory()
        }
        return decoded
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

/// Pure keyboard-driven state machine for OPad's unified Astra 6.3 / Omarchy Hold Menu
/// (`Shot` | `Record`, `W`/`F`/`D`/`L`, `R`, `A`/`M`, `1`–`4`, arrows/Tab, `Enter`, `Esc`, `H` hotkey picker).
struct MogCapHoldMenu: Equatable, Sendable {
    enum Key: Equatable, Sendable {
        case up, down, left, right, tab, enter, escape
        case digit(Int)
        case letter(String)
        case other
    }

    enum Outcome: Equatable, Sendable {
        case stay
        case cancel
        case runShot(MogCapCaptureTarget)
        case startRecord(MogCapCaptureTarget)
        case stopRecord
        case openHotkeyPicker
    }

    var kind: MogCapCaptureKind
    var selectedTarget: MogCapCaptureTarget
    var recordMic: Bool
    var recordSystemAudio: Bool
    var isRecording: Bool

    init(memory: MogCapQuickCaptureMemory, isRecording: Bool) {
        self.kind = memory.kind
        let available = MogCapCaptureTarget.targets(for: memory.kind)
        self.selectedTarget = available.contains(memory.target) ? memory.target : available[0]
        self.recordMic = memory.recordMic
        self.recordSystemAudio = memory.recordSystemAudio
        self.isRecording = isRecording
    }

    var targets: [MogCapCaptureTarget] {
        MogCapCaptureTarget.targets(for: kind)
    }

    var selectedIndex: Int {
        targets.firstIndex(of: selectedTarget) ?? 0
    }

    mutating func setKind(_ next: MogCapCaptureKind) {
        kind = next
        let list = MogCapCaptureTarget.targets(for: next)
        if !list.contains(selectedTarget) {
            selectedTarget = list[0]
        }
    }

    mutating func press(_ key: Key) -> Outcome {
        let list = targets
        switch key {
        case .escape:
            return .cancel
        case .up:
            let nextIdx = (selectedIndex + list.count - 1) % list.count
            selectedTarget = list[nextIdx]
            return .stay
        case .down:
            let nextIdx = (selectedIndex + 1) % list.count
            selectedTarget = list[nextIdx]
            return .stay
        case .left, .right, .tab:
            setKind(kind == .shot ? .record : .shot)
            return .stay
        case .enter:
            if kind == .record {
                return isRecording ? .stopRecord : .startRecord(selectedTarget)
            }
            return .runShot(selectedTarget)
        case .digit(let n):
            guard n >= 1, n <= list.count else { return .stay }
            let target = list[n - 1]
            selectedTarget = target
            if kind == .record {
                return isRecording ? .stopRecord : .startRecord(target)
            }
            return .runShot(target)
        case .letter(let raw):
            switch raw.uppercased() {
            case "R":
                if isRecording { return .stopRecord }
                setKind(kind == .shot ? .record : .shot)
                return .stay
            case "A":
                if kind == .record && !isRecording {
                    recordSystemAudio.toggle()
                }
                return .stay
            case "M":
                if kind == .record && !isRecording {
                    recordMic.toggle()
                }
                return .stay
            case "H":
                return .openHotkeyPicker
            case "W":
                selectedTarget = .currentTile
                return kind == .record ? (isRecording ? .stopRecord : .startRecord(.currentTile)) : .runShot(.currentTile)
            case "F":
                selectedTarget = .fullDesktop
                return kind == .record ? (isRecording ? .stopRecord : .startRecord(.fullDesktop)) : .runShot(.fullDesktop)
            case "D":
                selectedTarget = .region
                return kind == .record ? (isRecording ? .stopRecord : .startRecord(.region)) : .runShot(.region)
            case "L":
                if kind == .shot {
                    selectedTarget = .longScroll
                    return .runShot(.longScroll)
                }
                return .stay
            default:
                return .stay
            }
        case .other:
            return .stay
        }
    }
}

// MARK: - Configurable Capture Trigger Hotkey & Conflict Checker

/// Persisted MogCap capture trigger hotkey (replaces hardcoded `⌥⇧C` trigger) with conflict detection.
struct MogCapHotkey: Codable, Equatable, Hashable, Sendable {
    static let preferenceKey = "mogcap.hotkey"

    /// Canonical single-character key label (`"C"`, `"P"`, `"S"`, `"4"`, etc.).
    var key: String
    var alternate: Bool
    var shift: Bool
    var control: Bool
    var command: Bool

    init(
        key: String,
        alternate: Bool = true,
        shift: Bool = true,
        control: Bool = false,
        command: Bool = false
    ) {
        let cleaned = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.key = cleaned.isEmpty ? "C" : String(cleaned.prefix(1))
        self.alternate = alternate
        self.shift = shift
        self.control = control
        self.command = command
    }

    static let defaultHotkey = MogCapHotkey(key: "C", alternate: true, shift: true, control: false, command: false)

    static let presets: [MogCapHotkey] = [
        defaultHotkey,
        MogCapHotkey(key: "C", alternate: true, shift: false, control: true, command: false),
        MogCapHotkey(key: "P", alternate: true, shift: false, control: true, command: false),
        MogCapHotkey(key: "P", alternate: true, shift: true, control: true, command: false),
        MogCapHotkey(key: "S", alternate: true, shift: false, control: true, command: false),
        MogCapHotkey(key: "C", alternate: true, shift: true, control: true, command: false),
    ]

    /// Compact badge shown in the Hold Menu footer chip (e.g. `"⌥⇧C"`).
    var badge: String {
        var out = ""
        if control { out += "⌃" }
        if alternate { out += "⌥" }
        if shift { out += "⇧" }
        if command { out += "⌘" }
        out += key
        return out
    }

    /// Spaced display string (e.g. `"⌥ ⇧ C"`).
    var displayTitle: String {
        var parts: [String] = []
        if control { parts.append("⌃") }
        if alternate { parts.append("⌥") }
        if shift { parts.append("⇧") }
        if command { parts.append("⌘") }
        parts.append(key)
        return parts.joined(separator: " ")
    }

    /// Canonical signature matching modifiers + uppercase key for deterministic conflict checking.
    var signature: String {
        "\(control ? "C" : "")\(alternate ? "A" : "")\(shift ? "S" : "")\(command ? "M" : "")+\(key)"
    }

    /// Requires at least one modifier key so plain typing is never hijacked.
    var isValid: Bool {
        (alternate || control || command) && key.count == 1
    }

    /// Returns descriptions of any existing bindings colliding with `self`.
    func conflicts(in existing: [(signature: String, action: String, title: String)]) -> [String] {
        let sig = signature
        return existing
            .filter { $0.signature == sig && $0.action != "capture-annotate" && $0.action != "capture-quick" }
            .map(\.title)
    }

    static func stored(in defaults: UserDefaults = .standard) -> MogCapHotkey {
        guard let data = defaults.data(forKey: preferenceKey),
              let decoded = try? JSONDecoder().decode(MogCapHotkey.self, from: data),
              decoded.isValid else {
            return defaultHotkey
        }
        return decoded
    }

    static func save(_ hotkey: MogCapHotkey, in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(hotkey) {
            defaults.set(data, forKey: preferenceKey)
        }
    }
}

// MARK: - AI Note Hardware-Keyboard Shortcuts

/// Hardware-keyboard shortcuts inside AI Note (matching Omarchy Linux `mogcap_review_ui.py:1385`).
enum MogCapReviewKey: Equatable, Sendable {
    case pin                // P / C
    case draw               // D
    case erase              // E
    case colorDigit(Int)    // 1..9 -> index 0..8, 0 -> index 9 (when in Draw/Erase)
    case undo               // Z / Cmd+Z / Ctrl+Z
    case togglePlayPause    // Space (video)
    case scrubBackward      // Left arrow (-0.1s, video)
    case scrubForward       // Right arrow (+0.1s, video)
    case done               // Enter / Cmd+Enter / Ctrl+Enter
    case escape             // Esc (back from Done sheet, else close)
}

enum MogCapReviewKeyEffect: Equatable, Sendable {
    case handled
    case triggerPlayPause
    case triggerSeek(Double)
    case triggerDone
    case triggerEscape
    case ignored
}

// MARK: - Astra v3 10-Color Full-Spectrum Palette

/// One swatch in Astra v3's 10-color annotation spectrum.
struct MogCapColorSwatch: Equatable, Hashable, Sendable, Identifiable {
    let index: Int
    let name: String
    let hex: String
    let r: Double
    let g: Double
    let b: Double

    var id: Int { index }

    /// Pin numeral foreground hex (`#ffffff` on dark `ink`, `#1e2230` on all bright colors).
    var pinForegroundHex: String {
        index == 9 ? "#ffffff" : "#1e2230"
    }

    var pinForegroundRGB: (r: Double, g: Double, b: Double) {
        index == 9 ? (1.0, 1.0, 1.0) : (0x1e / 255.0, 0x22 / 255.0, 0x30 / 255.0)
    }

    /// Halo color painted underneath freehand/shape strokes so ink reads on both light and dark themes.
    var haloRGBA: (r: Double, g: Double, b: Double, a: Double) {
        if index == 9 {
            return (1.0, 1.0, 1.0, 0.75)
        }
        return (12.0 / 255.0, 14.0 / 255.0, 22.0 / 255.0, 0.5)
    }

    static let inkHex = "#1e2230"

    /// Exact 10 full-spectrum colors from Astra v3 (`mogcap-review-astra-v3.html`).
    static let spectrum: [MogCapColorSwatch] = [
        swatch(0, "coral", "#ff725e"),
        swatch(1, "orange", "#ff922d"),
        swatch(2, "gold", "#ffca4b"),
        swatch(3, "mint", "#43d889"),
        swatch(4, "cyan", "#26d7e7"),
        swatch(5, "blue", "#358afe"),
        swatch(6, "violet", "#a377ff"),
        swatch(7, "pink", "#ff60b4"),
        swatch(8, "white", "#ffffff"),
        swatch(9, "ink", "#1e2230")
    ]

    static func clamped(_ index: Int) -> MogCapColorSwatch {
        let safe = max(0, min(spectrum.count - 1, index))
        return spectrum[safe]
    }

    private static func swatch(_ index: Int, _ name: String, _ hex: String) -> MogCapColorSwatch {
        let stripped = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt32(stripped, radix: 16) ?? 0
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return MogCapColorSwatch(index: index, name: name, hex: hex, r: r, g: g, b: b)
    }
}

// MARK: - Review Modes & Geometry

/// Top-level 2-mode Astra v3 review switch.
enum MogCapMode: String, Codable, Equatable, Sendable {
    case pin
    case draw
}

/// Active sub-tool inside the Draw tray (ONLY visible when `mode == .draw`).
enum MogCapDrawSubTool: Codable, Equatable, Sendable {
    case marker(colorIndex: Int)
    case eraser

    var isEraser: Bool {
        if case .eraser = self { return true }
        return false
    }

    var markerColorIndex: Int? {
        if case .marker(let index) = self { return index }
        return nil
    }
}

/// Normalized 2D coordinate in `[0, 1] × [0, 1]` relative to the capture frame.
struct MogCapPoint: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = Self.clampUnit(x)
        self.y = Self.clampUnit(y)
    }

    static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(0, min(1, value))
    }

    func pixelPoint(width: Int, height: Int) -> (x: Double, y: Double) {
        (x * Double(max(1, width)), y * Double(max(1, height)))
    }

    func roundedPixels(width: Int, height: Int) -> (x: Int, y: Int) {
        let px = pixelPoint(width: width, height: height)
        return (Int(px.x.rounded()), Int(px.y.rounded()))
    }
}

/// Normalized bounding box in `[0, 1] × [0, 1]`.
struct MogCapNormRect: Codable, Equatable, Hashable, Sendable {
    var minX: Double
    var minY: Double
    var maxX: Double
    var maxY: Double

    init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let x0 = MogCapPoint.clampUnit(min(minX, maxX))
        let x1 = MogCapPoint.clampUnit(max(minX, maxX))
        let y0 = MogCapPoint.clampUnit(min(minY, maxY))
        let y1 = MogCapPoint.clampUnit(max(minY, maxY))
        self.minX = x0
        self.minY = y0
        self.maxX = x1
        self.maxY = y1
    }

    func pixelBounds(width: Int, height: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        let w = Double(max(1, width))
        let h = Double(max(1, height))
        return (
            Int((minX * w).rounded()),
            Int((minY * h).rounded()),
            Int((maxX * w).rounded()),
            Int((maxY * h).rounded())
        )
    }
}

// MARK: - Pins & Strokes

/// Figma-style numbered comment pin anchored to a normalized point (and optional clip timestamp).
struct MogCapPin: Codable, Equatable, Hashable, Sendable, Identifiable {
    let id: UUID
    var position: MogCapPoint
    var text: String
    var colorIndex: Int
    var timestampSec: Double?

    init(
        id: UUID = UUID(),
        position: MogCapPoint,
        text: String = "",
        colorIndex: Int = 0,
        timestampSec: Double? = nil
    ) {
        self.id = id
        self.position = position
        self.text = text
        self.colorIndex = MogCapColorSwatch.clamped(colorIndex).index
        self.timestampSec = timestampSec
    }

    var swatch: MogCapColorSwatch { MogCapColorSwatch.clamped(colorIndex) }
}

/// Pin paired with its deterministic 1-based display number.
struct MogCapNumberedPin: Equatable, Hashable, Sendable, Identifiable {
    let number: Int
    let pin: MogCapPin

    var id: UUID { pin.id }
}

/// Recognized geometric shape of a committed stroke (matching Astra v3 `tidy()`).
enum MogCapStrokeShape: Codable, Equatable, Hashable, Sendable {
    case freehand
    case circle(cx: Double, cy: Double, rx: Double, ry: Double)
    case arrow(from: MogCapPoint, to: MogCapPoint)
}

/// Committed annotation stroke on the canvas (optional timestamp for video clips).
struct MogCapStroke: Codable, Equatable, Hashable, Sendable, Identifiable {
    let id: UUID
    var points: [MogCapPoint]
    var shape: MogCapStrokeShape
    var boundingBox: MogCapNormRect
    var colorIndex: Int
    var timestampSec: Double?

    init(
        id: UUID = UUID(),
        points: [MogCapPoint],
        shape: MogCapStrokeShape,
        boundingBox: MogCapNormRect,
        colorIndex: Int,
        timestampSec: Double? = nil
    ) {
        self.id = id
        self.points = points
        self.shape = shape
        self.boundingBox = boundingBox
        self.colorIndex = MogCapColorSwatch.clamped(colorIndex).index
        self.timestampSec = timestampSec
    }

    var swatch: MogCapColorSwatch { MogCapColorSwatch.clamped(colorIndex) }

    /// Human-readable description for AI Review Markdown (matches Astra v3 `sketchWords`).
    func descriptionText(mediaWidth: Int, mediaHeight: Int) -> String {
        let colorName = swatch.name
        switch shape {
        case .arrow(let from, let to):
            let a = from.roundedPixels(width: mediaWidth, height: mediaHeight)
            let b = to.roundedPixels(width: mediaWidth, height: mediaHeight)
            return "\(colorName) arrow from (\(a.x), \(a.y)) to (\(b.x), \(b.y))"
        case .circle:
            let bb = boundingBox.pixelBounds(width: mediaWidth, height: mediaHeight)
            return "\(colorName) circle around (\(bb.x0), \(bb.y0)) to (\(bb.x1), \(bb.y1))"
        case .freehand:
            let bb = boundingBox.pixelBounds(width: mediaWidth, height: mediaHeight)
            return "\(colorName) line around (\(bb.x0), \(bb.y0)) to (\(bb.x1), \(bb.y1))"
        }
    }
}

// MARK: - Stroke Smoothing, Shape Recognition & Hit Testing

enum MogCapStrokeTidy {
    private static func dist(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        hypot(a.0 - b.0, a.1 - b.1)
    }

    /// Ramer-Douglas-Peucker simplification in pixel space.
    private static func rdp(_ pts: [(Double, Double)], eps: Double) -> [(Double, Double)] {
        guard pts.count >= 2 else { return pts }
        var maxDist = 0.0
        var splitIndex = 0
        let a = pts[0]
        let b = pts[pts.count - 1]
        let chord = max(1e-9, dist(a, b))
        if pts.count > 2 {
            for i in 1..<(pts.count - 1) {
                let p = pts[i]
                let d = abs((b.0 - a.0) * (a.1 - p.1) - (a.0 - p.0) * (b.1 - a.1)) / chord
                if d > maxDist {
                    maxDist = d
                    splitIndex = i
                }
            }
        }
        if maxDist > eps, splitIndex > 0, splitIndex < pts.count - 1 {
            let left = rdp(Array(pts[0...splitIndex]), eps: eps)
            let right = rdp(Array(pts[splitIndex..<pts.count]), eps: eps)
            return Array(left.dropLast()) + right
        }
        return [a, b]
    }

    /// Tidies raw normalized points into a circle, arrow, or RDP-smoothed freehand stroke.
    /// Returns `nil` when the stroke is shorter than 14 px in media space (accidental tap).
    static func tidy(
        points: [MogCapPoint],
        colorIndex: Int,
        timestampSec: Double?,
        mediaWidth: Int,
        mediaHeight: Int,
        id: UUID = UUID()
    ) -> MogCapStroke? {
        guard points.count >= 2 else { return nil }
        let w = Double(max(1, mediaWidth))
        let h = Double(max(1, mediaHeight))
        let px = points.map { ($0.x * w, $0.y * h) }

        var totalLen = 0.0
        var x0 = Double.greatestFiniteMagnitude
        var y0 = Double.greatestFiniteMagnitude
        var x1 = -Double.greatestFiniteMagnitude
        var y1 = -Double.greatestFiniteMagnitude

        for i in 0..<px.count {
            let q = px[i]
            if i > 0 { totalLen += dist(q, px[i - 1]) }
            x0 = min(x0, q.0)
            y0 = min(y0, q.1)
            x1 = max(x1, q.0)
            y1 = max(y1, q.1)
        }
        guard totalLen >= 14.0 else { return nil }

        let bb = MogCapNormRect(minX: x0 / w, minY: y0 / h, maxX: x1 / w, maxY: y1 / h)
        let a = px[0]
        let b = px[px.count - 1]
        let chord = dist(a, b)
        let cx = (x0 + x1) / 2.0
        let cy = (y0 + y1) / 2.0
        let rx = (x1 - x0) / 2.0
        let ry = (y1 - y0) / 2.0

        // Closed loop -> circle/ellipse (Astra v3 lines 107-108).
        if totalLen > 90.0 && chord < totalLen * 0.22 && rx > 8.0 && ry > 8.0 {
            var dev = 0.0
            for q in px {
                dev += abs(hypot((q.0 - cx) / rx, (q.1 - cy) / ry) - 1.0)
            }
            if dev / Double(px.count) < 0.24 {
                return MogCapStroke(
                    id: id,
                    points: [
                        MogCapPoint(x: (cx - rx) / w, y: cy / h),
                        MogCapPoint(x: (cx + rx) / w, y: cy / h)
                    ],
                    shape: .circle(cx: cx / w, cy: cy / h, rx: rx / w, ry: ry / h),
                    boundingBox: bb,
                    colorIndex: colorIndex,
                    timestampSec: timestampSec
                )
            }
        }

        // Straight segment -> arrow (Astra v3 lines 109-110).
        if chord > 40.0 {
            var maxDev = 0.0
            for q in px {
                let d = abs((b.0 - a.0) * (a.1 - q.1) - (a.0 - q.0) * (b.1 - a.1)) / chord
                if d > maxDev { maxDev = d }
            }
            if maxDev < max(6.0, chord * 0.07) {
                let from = MogCapPoint(x: a.0 / w, y: a.1 / h)
                let to = MogCapPoint(x: b.0 / w, y: b.1 / h)
                return MogCapStroke(
                    id: id,
                    points: [from, to],
                    shape: .arrow(from: from, to: to),
                    boundingBox: bb,
                    colorIndex: colorIndex,
                    timestampSec: timestampSec
                )
            }
        }

        // Freehand curve -> RDP smoothed (Astra v3 line 111).
        let simplified = rdp(px, eps: 2.2).map { MogCapPoint(x: $0.0 / w, y: $0.1 / h) }
        return MogCapStroke(
            id: id,
            points: simplified,
            shape: .freehand,
            boundingBox: bb,
            colorIndex: colorIndex,
            timestampSec: timestampSec
        )
    }
}

enum MogCapStrokeHitTest {
    /// Returns true if normalized `point` lies within `tolerancePx` (in media pixels) of `stroke`'s rendered outline.
    static func hits(
        stroke: MogCapStroke,
        at point: MogCapPoint,
        mediaWidth: Int,
        mediaHeight: Int,
        tolerancePx: Double = 14.0
    ) -> Bool {
        let w = Double(max(1, mediaWidth))
        let h = Double(max(1, mediaHeight))
        let p = (point.x * w, point.y * h)
        let tol = max(4.0, tolerancePx)

        switch stroke.shape {
        case .circle(let cxN, let cyN, let rxN, let ryN):
            let cx = cxN * w
            let cy = cyN * h
            let rx = max(1.0, rxN * w)
            let ry = max(1.0, ryN * h)
            // Sample 48 segments around the ellipse perimeter for exact Euclidean hit testing.
            let steps = 48
            var prev = (cx + rx, cy)
            for i in 1...steps {
                let angle = (Double(i) / Double(steps)) * 2.0 * Double.pi
                let next = (cx + cos(angle) * rx, cy + sin(angle) * ry)
                if distanceToSegment(p, prev, next) <= tol { return true }
                prev = next
            }
            return false

        case .arrow(let from, let to):
            let a = (from.x * w, from.y * h)
            let b = (to.x * w, to.y * h)
            if distanceToSegment(p, a, b) <= tol { return true }
            let angle = atan2(b.1 - a.1, b.0 - a.0)
            let wingLen = 24.0
            let wing1 = (b.0 - wingLen * cos(angle - 0.5), b.1 - wingLen * sin(angle - 0.5))
            let wing2 = (b.0 - wingLen * cos(angle + 0.5), b.1 - wingLen * sin(angle + 0.5))
            return distanceToSegment(p, wing1, b) <= tol || distanceToSegment(p, wing2, b) <= tol

        case .freehand:
            let pts = stroke.points.map { ($0.x * w, $0.y * h) }
            guard pts.count >= 2 else { return false }
            // Match the exact quadratic-midpoint curve traced during rendering.
            if pts.count == 2 {
                return distanceToSegment(p, pts[0], pts[1]) <= tol
            }
            var cur = pts[0]
            for i in 1..<(pts.count - 1) {
                let ctrl = pts[i]
                let mid = ((pts[i].0 + pts[i + 1].0) * 0.5, (pts[i].1 + pts[i + 1].1) * 0.5)
                if hitsQuadratic(p, p0: cur, p1: ctrl, p2: mid, tolerance: tol) { return true }
                cur = mid
            }
            return distanceToSegment(p, cur, pts[pts.count - 1]) <= tol
        }
    }

    private static func hitsQuadratic(
        _ p: (Double, Double),
        p0: (Double, Double),
        p1: (Double, Double),
        p2: (Double, Double),
        tolerance: Double
    ) -> Bool {
        let subdivisions = 6
        var prev = p0
        for step in 1...subdivisions {
            let t = Double(step) / Double(subdivisions)
            let u = 1.0 - t
            let x = u * u * p0.0 + 2.0 * u * t * p1.0 + t * t * p2.0
            let y = u * u * p0.1 + 2.0 * u * t * p1.1 + t * t * p2.1
            let next = (x, y)
            if distanceToSegment(p, prev, next) <= tolerance { return true }
            prev = next
        }
        return false
    }

    static func distanceToSegment(
        _ p: (Double, Double),
        _ a: (Double, Double),
        _ b: (Double, Double)
    ) -> Double {
        let dx = b.0 - a.0
        let dy = b.1 - a.1
        let lenSq = dx * dx + dy * dy
        if lenSq <= 1e-12 {
            return hypot(p.0 - a.0, p.1 - a.1)
        }
        let proj = max(0.0, min(1.0, ((p.0 - a.0) * dx + (p.1 - a.1) * dy) / lenSq))
        let cx = a.0 + proj * dx
        let cy = a.1 + proj * dy
        return hypot(p.0 - cx, p.1 - cy)
    }
}

// MARK: - Timeline & Contact Sheet Models

/// Grouped numbered pin tick on the video timeline scrubber (`1` or `1·2`).
struct MogCapTimelineTick: Equatable, Sendable, Identifiable {
    let timestampSec: Double
    let fraction: Double
    let label: String
    let colorIndex: Int
    let pinNumbers: [Int]

    var id: String { "\(timestampSec)-\(label)" }
}

/// Stroke visibility range bar beneath the video timeline scrubber.
struct MogCapTimelineStrokeRange: Equatable, Sendable, Identifiable {
    let id: UUID
    let timestampSec: Double
    let startFraction: Double
    let widthFraction: Double
    let colorIndex: Int
}

/// One grouped timestamp moment in a video review contact sheet.
struct MogCapContactSheetMoment: Equatable, Sendable, Identifiable {
    let frameIndex: Int
    let timestampSec: Double
    let pins: [MogCapNumberedPin]
    let strokes: [MogCapStroke]

    var id: Int { frameIndex }
}

/// Deterministic contact sheet geometry for video review baking.
struct MogCapContactSheetLayout: Equatable, Sendable {
    static let frameWidth = 640
    static let frameHeight = 360
    static let captionHeight = 44

    let columns: Int
    let rows: Int
    let moments: [MogCapContactSheetMoment]

    var canvasWidth: Int { max(1, columns) * Self.frameWidth }
    var canvasHeight: Int { max(1, rows) * (Self.frameHeight + Self.captionHeight) }
}

// MARK: - Review Session State Machine (100% Deterministic & Tear-Testable)

/// Complete deterministic state machine matching Astra v3 (`mogcap-review-astra-v3.html`) 1:1.
struct MogCapReviewSession: Equatable, Sendable {
    static let defaultHoldDurationSec: Double = 1.5
    static let maxCommentLength = 200

    struct UndoSnapshot: Equatable, Sendable {
        let pins: [MogCapPin]
        let strokes: [MogCapStroke]
        let label: String
    }

    private struct DragState: Equatable, Sendable {
        let pinID: UUID
        let beforePins: [MogCapPin]
        let beforeStrokes: [MogCapStroke]
        var moved: Bool
    }

    private struct EraseSweepState: Equatable, Sendable {
        var lastPoint: MogCapPoint
        var removedCount: Int
        var preSweepPins: [MogCapPin]
        var preSweepStrokes: [MogCapStroke]
        var pushedUndo: Bool
    }

    let mediaWidth: Int
    let mediaHeight: Int
    let isVideo: Bool
    let durationSec: Double
    let holdDurationSec: Double

    private(set) var mode: MogCapMode = .pin
    private(set) var drawSubTool: MogCapDrawSubTool = .marker(colorIndex: 0)
    private(set) var selectedColorIndex: Int = 0

    private(set) var pins: [MogCapPin] = []
    private(set) var strokes: [MogCapStroke] = []
    private(set) var undoStack: [UndoSnapshot] = []

    // Active popover state (comment input on a pin)
    private(set) var editingPinID: UUID?
    private(set) var editingPinIsNew: Bool = false
    private(set) var editingDraftText: String = ""

    // Active live stroke points while drawing
    private(set) var liveStrokePoints: [MogCapPoint] = []
    private(set) var liveStrokeColorIndex: Int = 0
    private(set) var liveStrokeTimestampSec: Double?

    // Video playback / scrub state
    private(set) var currentTimeSec: Double = 0
    private(set) var isPlaying: Bool = false

    // Status message for screen readers / subtle status line
    private(set) var statusMessage: String

    // Internal transient gesture trackers
    private var preNewPinSnapshot: UndoSnapshot?
    private var activeDrag: DragState?
    private var activeEraseSweep: EraseSweepState?

    init(
        mediaWidth: Int = 1280,
        mediaHeight: Int = 720,
        isVideo: Bool = false,
        durationSec: Double = 0,
        holdDurationSec: Double = defaultHoldDurationSec
    ) {
        self.mediaWidth = max(1, mediaWidth)
        self.mediaHeight = max(1, mediaHeight)
        self.isVideo = isVideo
        self.durationSec = isVideo ? max(0.01, durationSec) : 0
        self.holdDurationSec = max(0.1, holdDurationSec)
        self.statusMessage = isVideo ? "Press play or scrub to a moment." : "Tap anywhere to pin a comment."
    }

    // MARK: Derived Queries

    /// True ONLY when Draw mode is active — governs the Draw sub-tray visibility (0 top-bar shift).
    var isDrawTrayVisible: Bool { mode == .draw }

    var isErasing: Bool { mode == .draw && drawSubTool.isEraser }

    var isDrawingLive: Bool { !liveStrokePoints.isEmpty }

    var isSweepingErase: Bool { activeEraseSweep != nil }

    var canUndo: Bool { !undoStack.isEmpty || editingPinIsNew }

    var hasMarks: Bool { !pins.isEmpty || !strokes.isEmpty }

    var currentColor: MogCapColorSwatch { MogCapColorSwatch.clamped(selectedColorIndex) }

    /// All pins numbered 1, 2, 3… (screenshots: creation order; clips: stable timestamp ascending).
    var numberedPins: [MogCapNumberedPin] {
        let ordered: [MogCapPin]
        if isVideo {
            ordered = pins.enumerated()
                .sorted { lhs, rhs in
                    let lt = lhs.element.timestampSec ?? 0
                    let rt = rhs.element.timestampSec ?? 0
                    if abs(lt - rt) > 0.0005 { return lt < rt }
                    return lhs.offset < rhs.offset
                }
                .map(\.element)
        } else {
            ordered = pins
        }
        return ordered.enumerated().map { MogCapNumberedPin(number: $0.offset + 1, pin: $0.element) }
    }

    func number(for pinID: UUID) -> Int? {
        numberedPins.first(where: { $0.id == pinID })?.number
    }

    func pin(withID id: UUID) -> MogCapPin? {
        pins.first(where: { $0.id == id })
    }

    /// True if a mark anchored at `timestampSec` is visible at the current playhead.
    func isVisible(timestampSec: Double?) -> Bool {
        guard isVideo else { return true }
        let t0 = timestampSec ?? 0
        return currentTimeSec >= t0 - 0.001 && currentTimeSec < t0 + holdDurationSec
    }

    /// Visible numbered pins at `currentTimeSec` (always all pins for screenshots).
    var visiblePins: [MogCapNumberedPin] {
        numberedPins.filter { isVisible(timestampSec: $0.pin.timestampSec) }
    }

    /// Visible strokes at `currentTimeSec` (always all strokes for screenshots).
    var visibleStrokes: [MogCapStroke] {
        strokes.filter { isVisible(timestampSec: $0.timestampSec) }
    }

    /// Stroke fade opacity in the final 0.3s of a clip mark's hold window (matches Astra v3 line 144).
    func opacity(for stroke: MogCapStroke) -> Double {
        guard isVideo else { return 1.0 }
        let t0 = stroke.timestampSec ?? 0
        guard isVisible(timestampSec: t0) else { return 0.0 }
        return max(0.0, min(1.0, (t0 + holdDurationSec - currentTimeSec) / 0.3))
    }

    /// Timeline pin ticks grouped by identical timestamp (matching Astra v3 line 167).
    var timelineTicks: [MogCapTimelineTick] {
        guard isVideo, durationSec > 0 else { return [] }
        var grouped: [(time: Double, colorIndex: Int, numbers: [Int])] = []
        for item in numberedPins {
            let t0 = item.pin.timestampSec ?? 0
            if let idx = grouped.firstIndex(where: { abs($0.time - t0) < 0.001 }) {
                grouped[idx].numbers.append(item.number)
            } else {
                grouped.append((t0, item.pin.colorIndex, [item.number]))
            }
        }
        return grouped.map { group in
            let frac = max(0, min(1, group.time / durationSec))
            let label = group.numbers.map(String.init).joined(separator: "·")
            return MogCapTimelineTick(
                timestampSec: group.time,
                fraction: frac,
                label: label,
                colorIndex: group.colorIndex,
                pinNumbers: group.numbers
            )
        }
    }

    /// Stroke hold-range markers along the video timeline (matching Astra v3 line 166).
    var timelineStrokeRanges: [MogCapTimelineStrokeRange] {
        guard isVideo, durationSec > 0 else { return [] }
        return strokes.map { s in
            let t0 = s.timestampSec ?? 0
            let start = max(0, min(1, t0 / durationSec))
            let end = max(start, min(1, min(durationSec, t0 + holdDurationSec) / durationSec))
            return MogCapTimelineStrokeRange(
                id: s.id,
                timestampSec: t0,
                startFraction: start,
                widthFraction: max(0.005, end - start),
                colorIndex: s.colorIndex
            )
        }
    }

    // MARK: Mode & Tool Switching

    mutating func setMode(_ next: MogCapMode) {
        guard !isDrawingLive && !isSweepingErase else { return }
        commitOpenPopoverIfNeeded()
        mode = next
        switch next {
        case .pin:
            statusMessage = "Tap anywhere to pin a comment."
        case .draw:
            drawSubTool = .marker(colorIndex: selectedColorIndex)
            statusMessage = "Drag to draw."
        }
    }

    mutating func selectColor(_ index: Int) {
        guard !isDrawingLive && !isSweepingErase else { return }
        let clamped = MogCapColorSwatch.clamped(index)
        selectedColorIndex = clamped.index
        drawSubTool = .marker(colorIndex: clamped.index)
        if mode != .draw {
            commitOpenPopoverIfNeeded()
            mode = .draw
        }
        statusMessage = clamped.name
    }

    mutating func selectEraser() {
        guard !isDrawingLive && !isSweepingErase else { return }
        commitOpenPopoverIfNeeded()
        mode = .draw
        drawSubTool = .eraser
        statusMessage = "Tap or sweep over a stroke to erase."
    }

    // MARK: Pins (Create / Edit / Drag / Delete)

    @discardableResult
    mutating func beginNewPin(at point: MogCapPoint, id: UUID = UUID()) -> UUID {
        commitOpenPopoverIfNeeded()
        if isVideo && isPlaying { pause() }
        let preSnapshot = UndoSnapshot(pins: pins, strokes: strokes, label: "Pin removed")
        let timestamp: Double? = isVideo ? quantizedTime(currentTimeSec) : nil
        // Pins use Astra v3 coral default (color index 0) so numbered callouts stay unmistakable.
        let pin = MogCapPin(
            id: id,
            position: point,
            text: "",
            colorIndex: 0,
            timestampSec: timestamp
        )
        pins.append(pin)
        editingPinID = pin.id
        editingPinIsNew = true
        editingDraftText = ""
        preNewPinSnapshot = preSnapshot
        statusMessage = "Enter saves · Esc cancels"
        return pin.id
    }

    mutating func beginEditPin(id: UUID) {
        guard let target = pin(withID: id) else { return }
        if editingPinID == id {
            commitOpenPopoverIfNeeded()
            return
        }
        commitOpenPopoverIfNeeded()
        if isVideo, let t0 = target.timestampSec {
            seek(to: t0)
        }
        editingPinID = id
        editingPinIsNew = false
        editingDraftText = target.text
        preNewPinSnapshot = nil
    }

    mutating func updateDraftText(_ text: String) {
        guard editingPinID != nil else { return }
        if text.count > Self.maxCommentLength {
            editingDraftText = String(text.prefix(Self.maxCommentLength))
        } else {
            editingDraftText = text
        }
    }

    mutating func saveEditingPin(text: String? = nil) {
        guard let id = editingPinID,
              let idx = pins.firstIndex(where: { $0.id == id }) else {
            editingPinID = nil
            editingPinIsNew = false
            editingDraftText = ""
            preNewPinSnapshot = nil
            return
        }
        let raw = text ?? editingDraftText
        let trimmed = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxCommentLength))
        let isNew = editingPinIsNew
        let pendingPreNew = preNewPinSnapshot

        editingPinID = nil
        editingPinIsNew = false
        editingDraftText = ""
        preNewPinSnapshot = nil

        if isNew {
            if let snap = pendingPreNew {
                undoStack.append(snap)
            }
            pins[idx].text = trimmed
        } else if pins[idx].text != trimmed {
            undoStack.append(UndoSnapshot(pins: pins, strokes: strokes, label: "Pin edit undone"))
            pins[idx].text = trimmed
        }

        let n = number(for: id) ?? (idx + 1)
        let suffix = isVideo ? " at \(Self.formatTimestamp(pins[idx].timestampSec ?? 0))" : ""
        statusMessage = "Pin \(n)\(trimmed.isEmpty ? " kept with no note" : " saved")\(suffix)"
    }

    mutating func cancelEditingPin() {
        guard let id = editingPinID else { return }
        let isNew = editingPinIsNew
        editingPinID = nil
        editingPinIsNew = false
        editingDraftText = ""
        preNewPinSnapshot = nil

        if isNew {
            pins.removeAll { $0.id == id }
            statusMessage = "Pin cancelled"
        }
    }

    @discardableResult
    mutating func deletePin(id: UUID) -> Bool {
        guard let idx = pins.firstIndex(where: { $0.id == id }) else { return false }
        let n = number(for: id) ?? (idx + 1)
        // If deleting a brand-new uncommitted pin, behave like cancel (don't leave orphaned undo entry).
        if editingPinID == id && editingPinIsNew {
            cancelEditingPin()
            return true
        }
        if editingPinID == id {
            editingPinID = nil
            editingPinIsNew = false
            editingDraftText = ""
            preNewPinSnapshot = nil
        }
        undoStack.append(UndoSnapshot(pins: pins, strokes: strokes, label: "Pin restored"))
        pins.remove(at: idx)
        statusMessage = "Pin \(n) deleted"
        return true
    }

    mutating func beginDragPin(id: UUID) {
        guard pins.contains(where: { $0.id == id }) else { return }
        if isVideo && isPlaying { pause() }
        commitOpenPopoverIfNeeded()
        activeDrag = DragState(pinID: id, beforePins: pins, beforeStrokes: strokes, moved: false)
    }

    mutating func dragPin(id: UUID, to point: MogCapPoint) {
        guard let idx = pins.firstIndex(where: { $0.id == id }) else { return }
        if activeDrag?.pinID != id {
            beginDragPin(id: id)
        }
        let clamped = MogCapPoint(x: point.x, y: point.y)
        if pins[idx].position != clamped {
            pins[idx].position = clamped
            activeDrag?.moved = true
        }
    }

    mutating func endDragPin(id: UUID) {
        guard let drag = activeDrag, drag.pinID == id else {
            activeDrag = nil
            return
        }
        activeDrag = nil
        if drag.moved {
            undoStack.append(UndoSnapshot(pins: drag.beforePins, strokes: drag.beforeStrokes, label: "Pin move undone"))
            if let pin = pin(withID: id), let n = number(for: id) {
                let px = pin.position.roundedPixels(width: mediaWidth, height: mediaHeight)
                statusMessage = "Pin \(n) moved to (\(px.x), \(px.y))"
            }
        }
    }

    /// One-shot pin reposition (commits one undo entry if moved).
    @discardableResult
    mutating func movePin(id: UUID, to point: MogCapPoint) -> Bool {
        guard let idx = pins.firstIndex(where: { $0.id == id }) else { return false }
        commitOpenPopoverIfNeeded()
        let clamped = MogCapPoint(x: point.x, y: point.y)
        guard pins[idx].position != clamped else { return false }
        undoStack.append(UndoSnapshot(pins: pins, strokes: strokes, label: "Pin move undone"))
        pins[idx].position = clamped
        return true
    }

    // MARK: Drawing Strokes

    mutating func beginStroke(at point: MogCapPoint, colorIndex: Int? = nil) {
        guard !isSweepingErase else { return }
        commitOpenPopoverIfNeeded()
        if isVideo && isPlaying { pause() }
        let idx = MogCapColorSwatch.clamped(colorIndex ?? selectedColorIndex).index
        liveStrokeColorIndex = idx
        liveStrokeTimestampSec = isVideo ? quantizedTime(currentTimeSec) : nil
        liveStrokePoints = [MogCapPoint(x: point.x, y: point.y)]
    }

    mutating func appendStrokePoint(_ point: MogCapPoint) {
        guard !liveStrokePoints.isEmpty else { return }
        let next = MogCapPoint(x: point.x, y: point.y)
        if let last = liveStrokePoints.last {
            let dx = (next.x - last.x) * Double(mediaWidth)
            let dy = (next.y - last.y) * Double(mediaHeight)
            if hypot(dx, dy) < 1.5 { return }
        }
        liveStrokePoints.append(next)
    }

    @discardableResult
    mutating func endStroke(id: UUID = UUID()) -> MogCapStroke? {
        let raw = liveStrokePoints
        let color = liveStrokeColorIndex
        let timestamp = liveStrokeTimestampSec
        liveStrokePoints = []
        liveStrokeTimestampSec = nil

        guard let stroke = MogCapStrokeTidy.tidy(
            points: raw,
            colorIndex: color,
            timestampSec: timestamp,
            mediaWidth: mediaWidth,
            mediaHeight: mediaHeight,
            id: id
        ) else {
            return nil
        }
        undoStack.append(UndoSnapshot(pins: pins, strokes: strokes, label: "Sketch removed"))
        strokes.append(stroke)
        switch stroke.shape {
        case .circle: statusMessage = "Circle drawn"
        case .arrow: statusMessage = "Arrow drawn"
        case .freehand: statusMessage = "Stroke smoothed"
        }
        return stroke
    }

    mutating func cancelStroke() {
        liveStrokePoints = []
        liveStrokeTimestampSec = nil
    }

    /// Convenience for deterministic / programmatic tests: adds one stroke end-to-end.
    @discardableResult
    mutating func addStroke(points: [MogCapPoint], colorIndex: Int? = nil, id: UUID = UUID()) -> MogCapStroke? {
        guard let first = points.first else { return nil }
        beginStroke(at: first, colorIndex: colorIndex)
        for p in points.dropFirst() {
            liveStrokePoints.append(MogCapPoint(x: p.x, y: p.y))
        }
        return endStroke(id: id)
    }

    // MARK: Individual Stroke Eraser (Preserves Older & Newer Non-Hit Strokes)

    @discardableResult
    mutating func beginEraseSweep(at point: MogCapPoint, tolerancePx: Double = 14.0) -> Int {
        guard !isDrawingLive else { return 0 }
        commitOpenPopoverIfNeeded()
        if isVideo && isPlaying { pause() }
        let start = MogCapPoint(x: point.x, y: point.y)
        activeEraseSweep = EraseSweepState(
            lastPoint: start,
            removedCount: 0,
            preSweepPins: pins,
            preSweepStrokes: strokes,
            pushedUndo: false
        )
        return sweepErase(from: start, to: start, tolerancePx: tolerancePx)
    }

    @discardableResult
    mutating func continueEraseSweep(to point: MogCapPoint, tolerancePx: Double = 14.0) -> Int {
        guard let sweep = activeEraseSweep else { return 0 }
        let next = MogCapPoint(x: point.x, y: point.y)
        return sweepErase(from: sweep.lastPoint, to: next, tolerancePx: tolerancePx)
    }

    mutating func endEraseSweep() {
        activeEraseSweep = nil
    }

    /// One-shot tap eraser at a single point. Returns number of strokes erased (0 or 1).
    @discardableResult
    mutating func eraseAt(point: MogCapPoint, tolerancePx: Double = 14.0) -> Int {
        let count = beginEraseSweep(at: point, tolerancePx: tolerancePx)
        endEraseSweep()
        return count
    }

    private mutating func sweepErase(from: MogCapPoint, to: MogCapPoint, tolerancePx: Double) -> Int {
        guard var sweep = activeEraseSweep else { return 0 }
        let dxPx = (to.x - from.x) * Double(mediaWidth)
        let dyPx = (to.y - from.y) * Double(mediaHeight)
        let distPx = hypot(dxPx, dyPx)
        let steps = max(1, Int(ceil(distPx / 4.0)))
        var newlyRemoved = 0

        for step in 0...steps {
            if step == 0 && steps > 1 { continue }
            let frac = steps == 0 ? 1.0 : Double(step) / Double(steps)
            let sample = MogCapPoint(
                x: from.x + (to.x - from.x) * frac,
                y: from.y + (to.y - from.y) * frac
            )
            // Hit-test visible strokes from newest (top-most) to oldest, removing ONLY the hit stroke.
            if let hitIndex = strokes.indices.reversed().first(where: { idx in
                let candidate = strokes[idx]
                return isVisible(timestampSec: candidate.timestampSec) &&
                    MogCapStrokeHitTest.hits(
                        stroke: candidate,
                        at: sample,
                        mediaWidth: mediaWidth,
                        mediaHeight: mediaHeight,
                        tolerancePx: tolerancePx
                    )
            }) {
                if !sweep.pushedUndo {
                    undoStack.append(
                        UndoSnapshot(
                            pins: sweep.preSweepPins,
                            strokes: sweep.preSweepStrokes,
                            label: "Erase undone"
                        )
                    )
                    sweep.pushedUndo = true
                }
                strokes.remove(at: hitIndex)
                sweep.removedCount += 1
                newlyRemoved += 1
            }
        }

        sweep.lastPoint = to
        activeEraseSweep = sweep
        if newlyRemoved > 0 {
            let total = sweep.removedCount
            statusMessage = "Erased \(total) \(total == 1 ? "stroke" : "strokes") · Undo restores"
        }
        return newlyRemoved
    }

    // MARK: Full Undo

    @discardableResult
    mutating func undo() -> String? {
        if editingPinID != nil && editingPinIsNew {
            cancelEditingPin()
            return "Pin cancelled"
        }
        // Close any open non-new edit popover without adding a spurious history frame if unchanged.
        if editingPinID != nil {
            editingPinID = nil
            editingPinIsNew = false
            editingDraftText = ""
            preNewPinSnapshot = nil
        }
        guard !isDrawingLive && !isSweepingErase else { return nil }
        guard let snap = undoStack.popLast() else {
            statusMessage = "Nothing to undo"
            return nil
        }
        pins = snap.pins
        strokes = snap.strokes
        activeDrag = nil
        statusMessage = snap.label
        return snap.label
    }

    // MARK: Video Playback & Scrubbing

    mutating func seek(to seconds: Double) {
        guard isVideo else { return }
        commitOpenPopoverIfNeeded()
        isPlaying = false
        currentTimeSec = quantizedTime(seconds)
    }

    mutating func seek(fraction: Double) {
        guard isVideo else { return }
        let clamped = MogCapPoint.clampUnit(fraction)
        seek(to: clamped * durationSec)
    }

    mutating func togglePlayback() {
        guard isVideo else { return }
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    mutating func play() {
        guard isVideo else { return }
        commitOpenPopoverIfNeeded()
        if currentTimeSec >= durationSec - 0.001 {
            currentTimeSec = 0
        }
        isPlaying = true
    }

    mutating func pause() {
        isPlaying = false
    }

    mutating func advancePlayback(by deltaSec: Double) {
        guard isVideo, isPlaying, deltaSec > 0 else { return }
        let next = min(durationSec, currentTimeSec + deltaSec)
        currentTimeSec = quantizedTime(next)
        if currentTimeSec >= durationSec - 0.0005 {
            currentTimeSec = quantizedTime(durationSec)
            isPlaying = false
        }
    }

    // MARK: Contact Sheet Grouping & Deterministic AI Review Markdown

    /// Finalizes any open comment popover and pauses playback before export.
    mutating func prepareForExport() {
        commitOpenPopoverIfNeeded()
        cancelStroke()
        endEraseSweep()
        if let drag = activeDrag {
            endDragPin(id: drag.pinID)
        }
        if isVideo { pause() }
    }

    /// Groups video marks by timestamp ascending into deterministic contact-sheet frames.
    func contactSheetLayout(compactWidth: Bool = false) -> MogCapContactSheetLayout {
        guard isVideo else {
            let single = MogCapContactSheetMoment(
                frameIndex: 1,
                timestampSec: 0,
                pins: numberedPins,
                strokes: strokes
            )
            return MogCapContactSheetLayout(columns: 1, rows: 1, moments: [single])
        }

        let orderedPins = numberedPins
        var timestamps: [Double] = []
        for p in orderedPins {
            let t = quantizedTime(p.pin.timestampSec ?? 0)
            if !timestamps.contains(where: { abs($0 - t) < 0.001 }) {
                timestamps.append(t)
            }
        }
        for s in strokes {
            let t = quantizedTime(s.timestampSec ?? 0)
            if !timestamps.contains(where: { abs($0 - t) < 0.001 }) {
                timestamps.append(t)
            }
        }
        timestamps.sort()
        if timestamps.isEmpty {
            timestamps = [quantizedTime(currentTimeSec)]
        }

        let moments: [MogCapContactSheetMoment] = timestamps.enumerated().map { idx, t in
            let mp = orderedPins.filter { abs(quantizedTime($0.pin.timestampSec ?? 0) - t) < 0.001 }
            let ms = strokes.filter { abs(quantizedTime($0.timestampSec ?? 0) - t) < 0.001 }
            return MogCapContactSheetMoment(
                frameIndex: idx + 1,
                timestampSec: t,
                pins: mp,
                strokes: ms
            )
        }

        let count = moments.count
        let cols: Int
        if compactWidth && count <= 6 {
            cols = 1
        } else if count > 6 {
            cols = 3
        } else {
            cols = min(2, max(1, count))
        }
        let rows = Int(ceil(Double(count) / Double(max(1, cols))))
        return MogCapContactSheetLayout(columns: cols, rows: rows, moments: moments)
    }

    /// Generates deterministic Astra v3 AI Review Markdown with exact pixel coordinates, timestamps, and file paths.
    func generateReviewMarkdown(
        fileName: String,
        annotatedImagePath: String? = nil,
        originalMediaPath: String? = nil
    ) -> String {
        let P = numberedPins
        let S = strokes

        func pinLine(_ item: MogCapNumberedPin) -> String {
            let px = item.pin.position.roundedPixels(width: mediaWidth, height: mediaHeight)
            let note = item.pin.text.isEmpty ? "[no note: look here]" : item.pin.text
            return "\(item.number). (\(px.x), \(px.y)) \(note)"
        }

        var lines: [String] = []

        if !isVideo {
            lines.append("# Review: \(fileName) (\(mediaWidth)×\(mediaHeight))")
            lines.append("Positions are pixels from the top left. Match the numbers to the attached PNG.")
            lines.append("")
            if P.isEmpty {
                lines.append("(no pins)")
            } else {
                for item in P {
                    lines.append(pinLine(item))
                }
            }
            if !S.isEmpty {
                lines.append("")
                lines.append("Sketches:")
                for s in S {
                    lines.append("- \(s.descriptionText(mediaWidth: mediaWidth, mediaHeight: mediaHeight))")
                }
            }
        } else {
            let layout = contactSheetLayout()
            let pinWord = P.count == 1 ? "pin" : "pins"
            let sketchWord = S.count == 1 ? "sketch" : "sketches"
            let momentWord = layout.moments.count == 1 ? "moment" : "moments"
            lines.append("# Review: \(fileName) (\(Self.formatTimestamp(durationSec)), \(mediaWidth)×\(mediaHeight))")
            lines.append("\(P.count) \(pinWord), \(S.count) \(sketchWord) on \(layout.moments.count) \(momentWord). Each frame has its marks drawn in.")

            for moment in layout.moments {
                lines.append("")
                lines.append("## \(Self.formatTimestamp(moment.timestampSec)) · Frame \(moment.frameIndex)")
                for item in moment.pins {
                    lines.append(pinLine(item))
                }
                for s in moment.strokes {
                    lines.append("- \(s.descriptionText(mediaWidth: mediaWidth, mediaHeight: mediaHeight))")
                }
                if moment.pins.isEmpty && moment.strokes.isEmpty {
                    lines.append("(no marks)")
                }
            }
            lines.append("")
            lines.append("Positions are pixels from the top left of each original frame.")
        }

        var fileEntries: [String] = []
        if let annotatedImagePath, !annotatedImagePath.isEmpty {
            fileEntries.append("- Annotated: \(annotatedImagePath)")
        }
        if let originalMediaPath, !originalMediaPath.isEmpty {
            fileEntries.append("- Original: \(originalMediaPath)")
        }
        if !fileEntries.isEmpty {
            lines.append("")
            lines.append("Files:")
            lines.append(contentsOf: fileEntries)
        }

        return lines.joined(separator: "\n")
    }

    /// Applies a hardware-keyboard shortcut to the review session (matching Omarchy Linux `mogcap_review_ui.py`).
    @discardableResult
    mutating func applyKey(_ key: MogCapReviewKey) -> MogCapReviewKeyEffect {
        switch key {
        case .pin:
            setMode(.pin)
            return .handled
        case .draw:
            setMode(.draw)
            return .handled
        case .erase:
            selectEraser()
            return .handled
        case .colorDigit(let digit):
            guard mode == .draw, (0...9).contains(digit) else { return .ignored }
            let index = (digit + 9) % 10
            selectColor(index)
            return .handled
        case .undo:
            _ = undo()
            return .handled
        case .togglePlayPause:
            guard isVideo else { return .ignored }
            return .triggerPlayPause
        case .scrubBackward:
            guard isVideo else { return .ignored }
            return .triggerSeek(max(0, currentTimeSec - 0.1))
        case .scrubForward:
            guard isVideo else { return .ignored }
            return .triggerSeek(min(durationSec, currentTimeSec + 0.1))
        case .done:
            return .triggerDone
        case .escape:
            return .triggerEscape
        }
    }

    // MARK: Formatting Helpers

    /// Formats seconds as `MM:SS.cc` (`00:02.50`, `01:05.00`), matching Astra v3 `fmt(t)`.
    static func formatTimestamp(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let centiseconds = Int((clamped * 100.0).rounded())
        let mins = centiseconds / 6000
        let secs = (centiseconds % 6000) / 100
        let frac = centiseconds % 100
        return String(format: "%02d:%02d.%02d", mins, secs, frac)
    }

    /// Formats clip duration compactly (`00:10`, `01:25`).
    static func formatDurationShort(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let whole = Int(clamped.rounded())
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    /// Builds the lossless UTF-8 JSON payload embedded into the PNG `iTXt` chunk (`keyword: "mogcap_note"`).
    func embeddedNote(source: String) -> MogCapEmbeddedNote {
        let pinsPayload: [MogCapEmbeddedPin] = numberedPins.map { item in
            let px = item.pin.position.roundedPixels(width: mediaWidth, height: mediaHeight)
            let tVal: Double? = isVideo ? quantizedTime(item.pin.timestampSec ?? 0) : nil
            return MogCapEmbeddedPin(
                n: item.number,
                x: px.x,
                y: px.y,
                t: tVal,
                text: item.pin.text
            )
        }
        return MogCapEmbeddedNote(
            v: 1,
            kind: isVideo ? "video" : "image",
            source: source,
            width: mediaWidth,
            height: mediaHeight,
            pins: pinsPayload,
            strokes: strokes.count
        )
    }

    // MARK: Internal Helpers

    private mutating func commitOpenPopoverIfNeeded() {
        if editingPinID != nil {
            saveEditingPin()
        }
    }

    private func quantizedTime(_ seconds: Double) -> Double {
        let clamped = max(0, min(durationSec, seconds.isFinite ? seconds : 0))
        return (clamped * 100.0).rounded() / 100.0
    }
}

// MARK: - Lossless PNG iTXt Metadata (`mogcap_note`)

/// One pin entry in the `mogcap_note` PNG `iTXt` JSON schema.
struct MogCapEmbeddedPin: Codable, Equatable, Sendable {
    let n: Int
    let x: Int
    let y: Int
    let t: Double?
    let text: String

    enum CodingKeys: String, CodingKey {
        case n, x, y, t, text
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(n, forKey: .n)
        try container.encode(x, forKey: .x)
        try container.encode(y, forKey: .y)
        if let t {
            try container.encode(t, forKey: .t)
        } else {
            try container.encodeNil(forKey: .t)
        }
        try container.encode(text, forKey: .text)
    }
}

/// Lossless UTF-8 JSON embedded inside every exported MogCap PNG under `iTXt` keyword `mogcap_note`.
/// Schema: `{"v":1,"kind":"image"|"video","source":...,"width":W,"height":H,"pins":[{"n":1,"x":px,"y":py,"t":null|sec,"text":"..."}],"strokes":N}`
struct MogCapEmbeddedNote: Codable, Equatable, Sendable {
    let v: Int
    let kind: String
    let source: String
    let width: Int
    let height: Int
    let pins: [MogCapEmbeddedPin]
    let strokes: Int

    func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    func encodeJSONString() throws -> String {
        String(decoding: try encodeJSON(), as: UTF8.self)
    }
}

/// Pure-Swift standard PNG `iTXt` chunk encoder/decoder with IEEE 802.3 CRC32.
/// Primary keyword is `ai_note` (1:1 aligned with Omarchy Linux `mogcap_review.py` and Astra 6.3),
/// with automatic read fallback for legacy `mogcap_note` chunks.
enum MogCapPNGMetadata {
    static let keyword = "ai_note"
    static let legacyKeyword = "mogcap_note"
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let iTXtType: [UInt8] = [0x69, 0x54, 0x58, 0x74] // "iTXt"
    private static let iendType: [UInt8] = [0x49, 0x45, 0x4E, 0x44] // "IEND"

    enum Error: Swift.Error, Equatable {
        case invalidPNG
        case missingIEND
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { n -> UInt32 in
            var c = UInt32(n)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset]) << 24
        let b1 = UInt32(data[offset + 1]) << 16
        let b2 = UInt32(data[offset + 2]) << 8
        let b3 = UInt32(data[offset + 3])
        return b0 | b1 | b2 | b3
    }

    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    /// Builds a standard uncompressed UTF-8 PNG `iTXt` chunk with IEEE 802.3 CRC32.
    static func makeITXtChunk(keyword: String = Self.keyword, utf8Text: Data) -> Data {
        var payload = Data()
        payload.append(contentsOf: keyword.utf8)
        payload.append(0x00) // keyword null separator
        payload.append(0x00) // compression flag = 0 (uncompressed)
        payload.append(0x00) // compression method = 0
        payload.append(0x00) // empty language tag + null separator
        payload.append(0x00) // empty translated keyword + null separator
        payload.append(utf8Text)

        var typeAndPayload = Data(capacity: 4 + payload.count)
        typeAndPayload.append(contentsOf: iTXtType)
        typeAndPayload.append(payload)
        let checksum = crc32(typeAndPayload)

        var chunk = Data(capacity: 12 + payload.count)
        appendUInt32BE(UInt32(payload.count), to: &chunk)
        chunk.append(typeAndPayload)
        appendUInt32BE(checksum, to: &chunk)
        return chunk
    }

    /// Embeds `note` as an uncompressed UTF-8 `iTXt` chunk (`keyword: "mogcap_note"`) right before `IEND`.
    /// Replaces any prior `mogcap_note` `iTXt` chunk so re-embedding is idempotent.
    static func embed(note: MogCapEmbeddedNote, into pngData: Data) throws -> Data {
        let jsonData = try note.encodeJSON()
        return try embed(keyword: keyword, utf8Text: jsonData, into: pngData)
    }

    static func embed(keyword: String = Self.keyword, utf8Text: Data, into pngData: Data) throws -> Data {
        guard pngData.count >= 8, Array(pngData.prefix(8)) == pngSignature else {
            throw Error.invalidPNG
        }
        let targetKeywordBytes = Data(keyword.utf8)
        var output = Data(capacity: pngData.count + utf8Text.count + 64)
        output.append(contentsOf: pngSignature)

        var offset = 8
        var inserted = false
        while offset + 12 <= pngData.count {
            let length = Int(readUInt32BE(pngData, at: offset))
            let chunkEnd = offset + 12 + length
            guard length >= 0, chunkEnd <= pngData.count else {
                throw Error.invalidPNG
            }
            let typeBytes = Array(pngData[(offset + 4)..<(offset + 8)])
            let payloadRange = (offset + 8)..<(offset + 8 + length)

            if typeBytes == iTXtType {
                // Skip any pre-existing chunk with the same keyword.
                let payload = pngData[payloadRange]
                if let nulIdx = payload.firstIndex(of: 0x00),
                   payload[payload.startIndex..<nulIdx] == targetKeywordBytes {
                    offset = chunkEnd
                    continue
                }
            }

            if typeBytes == iendType && !inserted {
                output.append(makeITXtChunk(keyword: keyword, utf8Text: utf8Text))
                inserted = true
            }

            output.append(pngData[offset..<chunkEnd])
            offset = chunkEnd
        }

        guard inserted else {
            throw Error.missingIEND
        }
        return output
    }

    /// Extracts and CRC-verifies the UTF-8 payload of an uncompressed `iTXt` chunk matching `keyword`.
    static func extractTextData(keyword: String = Self.keyword, from pngData: Data) -> Data? {
        guard pngData.count >= 8, Array(pngData.prefix(8)) == pngSignature else {
            return nil
        }
        let targetKeywordBytes = Data(keyword.utf8)
        var offset = 8
        while offset + 12 <= pngData.count {
            let length = Int(readUInt32BE(pngData, at: offset))
            let chunkEnd = offset + 12 + length
            guard length >= 0, chunkEnd <= pngData.count else { return nil }
            let typeBytes = Array(pngData[(offset + 4)..<(offset + 8)])
            if typeBytes == iTXtType {
                let storedCRC = readUInt32BE(pngData, at: offset + 8 + length)
                let typeAndPayload = Data(pngData[(offset + 4)..<(offset + 8 + length)])
                guard crc32(typeAndPayload) == storedCRC else { return nil }

                let payload = Data(pngData[(offset + 8)..<(offset + 8 + length)])
                guard let keyEnd = payload.firstIndex(of: 0x00),
                      payload[0..<keyEnd] == targetKeywordBytes else {
                    offset = chunkEnd
                    continue
                }
                // After keyword NUL: compressionFlag(1), compressionMethod(1), langTag + NUL, translatedKey + NUL, text
                let flagIdx = keyEnd + 1
                guard flagIdx + 2 < payload.count else { return nil }
                guard payload[flagIdx] == 0x00 else { return nil } // uncompressed UTF-8
                let langStart = flagIdx + 2
                guard let langEnd = payload[langStart...].firstIndex(of: 0x00) else { return nil }
                let transStart = langEnd + 1
                guard transStart < payload.count,
                      let transEnd = payload[transStart...].firstIndex(of: 0x00) else { return nil }
                let textStart = transEnd + 1
                return textStart <= payload.count ? Data(payload[textStart...]) : Data()
            }
            if typeBytes == iendType { break }
            offset = chunkEnd
        }
        return nil
    }

    /// Extracts and decodes the embedded `MogCapEmbeddedNote` from a PNG's `ai_note` (or legacy `mogcap_note`) `iTXt` chunk.
    static func extractNote(from pngData: Data) -> MogCapEmbeddedNote? {
        if let jsonData = extractTextData(keyword: keyword, from: pngData),
           let decoded = try? JSONDecoder().decode(MogCapEmbeddedNote.self, from: jsonData) {
            return decoded
        }
        if let legacyData = extractTextData(keyword: legacyKeyword, from: pngData),
           let decoded = try? JSONDecoder().decode(MogCapEmbeddedNote.self, from: legacyData) {
            return decoded
        }
        return nil
    }
}

