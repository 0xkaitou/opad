import CoreGraphics
import Foundation

/// What the on-screen display shows. Mirrors Omarchy's `swayosd` pill: a glyph, an optional label and an optional
/// progress bar, bottom-centre, sharp corners, 2 px active border, theme surface / foreground / accent colours.
/// Pure (Foundation + CoreGraphics): the SwiftUI side only draws `OSDContent` and fades it.
enum OSDEvent: Equatable {
    case volume(percent: Int, muted: Bool)
    /// Mute toggled; `percent` is the current output level, which the bar keeps showing (upstream).
    case mute(Bool, percent: Int)
    case brightness(percent: Int)
    case capsLock(Bool)
    case terminalZoom(points: Int)
    case dictation(OSDDictationPhase)
    case message(glyph: String, text: String)
}

enum OSDDictationPhase: Equatable { case listening, transcribing, inserted, failed(String) }

/// Which theme colour fills the progress bar and glyph.
enum OSDTone: Equatable { case accent, muted, error }

struct OSDContent: Equatable {
    var glyph: String
    var label: String?
    /// 0...1, nil for a pill without a bar.
    var progress: Double?
    var tone: OSDTone = .accent
    /// A listening dictation pill stays until the phase changes; every other pill dismisses on the timer.
    var persistent = false
}

/// Geometry from upstream `plugins/osd/Osd.qml`: 16 pt padding, 16 pt gap, 28 pt glyph, 142 x 6 bar, 14 pt bold readout,
/// 2 pt border, card height = border + padding + glyph + padding + border = 64, bottom margin 67.
/// Text and glyph ink widths are estimated from the monospace advance (0.6 em), since Core cannot measure fonts.
struct OSDMetrics: Equatable {
    var size: CGSize
    var bottomMargin: CGFloat
    static let radius: CGFloat = 0
    static let borderWidth: CGFloat = ShellGeometry.borderWidth
    static let padding: CGFloat = 16
    static let gap: CGFloat = 16
    static let messageGap: CGFloat = 11
    static let glyphSize: CGFloat = 28
    /// Progress OSDs pin the glyph column to the widest glyph so the bar does not move when the glyph changes.
    static let glyphColumn: CGFloat = 28
    static let barWidth: CGFloat = 142
    static let barHeight: CGFloat = 6
    static let labelSize: CGFloat = 14
    static let maxMessageWidth: CGFloat = 190
    static let height: CGFloat = borderWidth * 2 + padding * 2 + glyphSize
    static let bottomOffset: CGFloat = 67
    static let backgroundAlpha: Double = 0.97
    static let trackAlpha: Double = 0.45

    private static func textWidth(_ text: String) -> CGFloat { ceil(CGFloat(text.count) * labelSize * 0.6) }

    static func metrics(for content: OSDContent, in bounds: CGSize) -> OSDMetrics {
        let inner: CGFloat
        if content.progress != nil {
            let value = max(textWidth("100%"), textWidth(content.label ?? ""))
            inner = glyphColumn + gap + barWidth + gap + value
        } else if let label = content.label, !label.isEmpty {
            inner = glyphColumn + messageGap + min(textWidth(label), maxMessageWidth)
        } else {
            inner = glyphColumn
        }
        let width = borderWidth * 2 + padding * 2 + inner
        return OSDMetrics(size: CGSize(width: min(width, max(0, bounds.width - 24)), height: height), bottomMargin: bottomOffset)
    }

    static func frame(for content: OSDContent, in bounds: CGSize) -> CGRect {
        let m = metrics(for: content, in: bounds)
        return CGRect(x: (bounds.width - m.size.width) / 2, y: bounds.height - m.bottomMargin - m.size.height, width: m.size.width, height: m.size.height)
    }
}

enum OSDModel {
    /// Seconds a non-persistent pill stays up (upstream `duration` default 1200 ms).
    static let dismissDelay: TimeInterval = 1.2

    /// Font Awesome volume glyphs from upstream `OsdModel.js` / `omarchy-audio-output-volume`.
    static let volumeMuted = "\u{EEE8}", volumeLow = "\u{F026}", volumeMedium = "\u{F027}", volumeHigh = "\u{F028}"
    /// Upstream `iconFor("brightness")`: nf-md-monitor.
    static let brightness = "\u{F0379}"
    /// Upstream always passes `volume-high` unless muted or at 0 (then `volume-muted`); the glyph is never stepped.
    static func volumeGlyph(percent: Int, muted: Bool = false) -> String {
        muted || percent <= 0 ? volumeMuted : volumeHigh
    }

    static func content(for event: OSDEvent) -> OSDContent {
        switch event {
        case let .volume(percent, muted):
            let p = clamp(percent)
            return OSDContent(glyph: volumeGlyph(percent: p, muted: muted), label: "\(p)%", progress: Double(p) / 100)
        case let .mute(on, percent):
            // `-i volume-muted/-high -p percent`: the bar stays at the current level either way.
            let p = clamp(percent)
            return OSDContent(glyph: volumeGlyph(percent: p, muted: on), label: "\(p)%", progress: Double(p) / 100)
        case let .brightness(percent):
            let p = clamp(percent)
            return OSDContent(glyph: brightness, label: "\(p)%", progress: Double(p) / 100)
        case let .capsLock(on):
            return OSDContent(glyph: "󰪛", label: on ? "Caps Lock on" : "Caps Lock off", progress: nil, tone: on ? .accent : .muted)
        case let .terminalZoom(points):
            let size = TerminalZoom.clamp(points)
            let span = Double(TerminalZoom.maxSize - TerminalZoom.minSize)
            return OSDContent(glyph: "󰍉", label: "\(size) pt", progress: span > 0 ? Double(size - TerminalZoom.minSize) / span : 0)
        case let .dictation(phase):
            switch phase {
            case .listening: return OSDContent(glyph: "󰍬", label: "Listening", progress: nil, persistent: true)
            case .transcribing: return OSDContent(glyph: "󰍬", label: "Transcribing", progress: nil, tone: .muted, persistent: true)
            case .inserted: return OSDContent(glyph: "󰄬", label: "Inserted", progress: nil)
            case let .failed(reason): return OSDContent(glyph: "󰍭", label: reason, progress: nil, tone: .error)
            }
        case let .message(glyph, text):
            return OSDContent(glyph: glyph, label: text, progress: nil)
        }
    }

    private static func clamp(_ percent: Int) -> Int { min(100, max(0, percent)) }
}

/// Show / dismiss bookkeeping with a generation counter so a newer pill is never dismissed by an older timer.
struct OSDState: Equatable {
    private(set) var content: OSDContent?
    private(set) var generation = 0

    mutating func present(_ event: OSDEvent) -> Int {
        generation += 1
        content = OSDModel.content(for: event)
        return generation
    }

    /// Returns true when the pill was dismissed (the timer belonged to the current pill and it is not persistent).
    @discardableResult mutating func dismiss(generation token: Int) -> Bool {
        guard token == generation, let content, !content.persistent else { return false }
        self.content = nil
        return true
    }

    mutating func clear() { content = nil; generation += 1 }
}
