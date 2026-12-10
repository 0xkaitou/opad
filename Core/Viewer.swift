import CoreGraphics
import Foundation

// The Viewer tile (after Omarchy's image viewer and Papers): one file per window, chromeless, opened from Files
// ("Open in Window", Return on media or a PDF) or when another app hands OPad a file. Pure rules live here.

/// What a Viewer shows.
enum ViewerMedia: String, Equatable, Sendable {
    case image, video, audio, pdf

    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "aiff", "caf", "ogg", "opus"]

    static func of(_ name: String) -> ViewerMedia? {
        let ext = FileNaming.split(name.lowercased()).ext
        switch FilePreviewKind.of(name) {
        case .image: return .image
        case .pdf: return .pdf
        case .media: return videoExtensions.contains(ext) ? .video : (audioExtensions.contains(ext) ? .audio : nil)
        default: return nil
        }
    }
    /// Return in Files opens these in a Viewer window (text still goes to Notes, anything else to the Space preview).
    static func opensInViewer(_ name: String) -> Bool { of(name) != nil }
    /// Media whose Trim bar can cut a clip.
    var trims: Bool { self == .video || self == .audio }
}

/// Prev / next among the folder's files of the same kind (images step through images, PDFs through PDFs), in name order.
enum ViewerSiblings {
    static func list(of path: String, names: [String]) -> [String] {
        guard let media = ViewerMedia.of(FilePath.name(path)) else { return [path] }
        let folder = FilePath.parent(path)
        let same = names.filter { !$0.hasPrefix(".") && ViewerMedia.of($0) == media }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { FilePath.join(folder, $0) }
        return same.contains(path) ? same : [path]
    }
    /// The file `step` away from `path`, wrapping at both ends; `path` itself when it is alone.
    static func step(from path: String, in list: [String], by step: Int) -> String {
        guard let i = list.firstIndex(of: path), list.count > 1 else { return path }
        let n = list.count
        return list[((i + step) % n + n) % n]
    }
}

/// Zoom, pan and rotation of an image. Zoom 1 is "fit": the whole image inside the tile.
struct ImageTransform: Equatable {
    static let minZoom: CGFloat = 0.1, maxZoom: CGFloat = 20, step: CGFloat = 1.25
    var zoom: CGFloat = 1
    var offset: CGSize = .zero
    /// Clockwise quarter turns, 0...3.
    var quarterTurns = 0

    var isFit: Bool { zoom == 1 && offset == .zero }
    var degrees: Double { Double(quarterTurns * 90) }

    mutating func zoom(by factor: CGFloat) {
        zoom = min(Self.maxZoom, max(Self.minZoom, zoom * factor))
        if zoom <= 1 { offset = .zero }
    }
    mutating func zoomIn() { zoom(by: Self.step) }
    mutating func zoomOut() { zoom(by: 1 / Self.step) }
    mutating func fit() { zoom = 1; offset = .zero }
    /// Actual pixels: the zoom at which one image pixel is one point.
    mutating func actualSize(image: CGSize, in box: CGSize) {
        let fitted = Self.fitted(image, in: box, quarterTurns: quarterTurns)
        guard fitted.width > 0 else { return }
        zoom = min(Self.maxZoom, max(Self.minZoom, (quarterTurns % 2 == 0 ? image.width : image.height) / fitted.width))
        offset = .zero
    }
    mutating func rotate(clockwise: Bool) {
        quarterTurns = ((quarterTurns + (clockwise ? 1 : -1)) % 4 + 4) % 4
        offset = .zero
    }
    /// Pan, only while zoomed in.
    mutating func pan(by delta: CGSize) {
        guard zoom > 1 else { offset = .zero; return }
        offset = CGSize(width: offset.width + delta.width, height: offset.height + delta.height)
    }

    /// The size an image of `image` takes when fitted inside `box` (turned a quarter, width and height swap).
    static func fitted(_ image: CGSize, in box: CGSize, quarterTurns: Int = 0) -> CGSize {
        let size = quarterTurns % 2 == 0 ? image : CGSize(width: image.height, height: image.width)
        guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let scale = min(box.width / size.width, box.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

/// Keys a focused Viewer takes.
enum ViewerKey: Equatable {
    case previous, next, zoomIn, zoomOut, fit, actualSize, rotateRight, rotateLeft
    case playPause, markIn, markOut, find, findNext, findPrevious, pageUp, pageDown, escape

    /// `characters` as typed; `shift`/`command` from the modifier flags. Arrows and Space arrive as names.
    static func map(characters: String?, named: String? = nil, shift: Bool = false, command: Bool = false,
                    media: ViewerMedia) -> ViewerKey? {
        if command {
            switch characters?.lowercased() {
            case "=", "+": return .zoomIn
            case "-": return .zoomOut
            case "0": return .fit
            case "f": return media == .pdf ? .find : nil
            case "g": return media == .pdf ? (shift ? .findPrevious : .findNext) : nil
            default: return nil
            }
        }
        switch named {
        case "left": return media == .pdf ? .pageUp : .previous
        case "right": return media == .pdf ? .pageDown : .next
        case "up": return media == .pdf ? .pageUp : nil
        case "down": return media == .pdf ? .pageDown : nil
        case "space": return media.trims ? .playPause : (media == .pdf ? (shift ? .pageUp : .pageDown) : .next)
        case "escape": return .escape
        default: break
        }
        switch characters {
        case "+", "=": return .zoomIn
        case "-", "_": return .zoomOut
        case "0", "f", "w": return media == .image || media == .pdf ? .fit : nil
        case "1": return media == .image ? .actualSize : nil
        case "r": return media == .image ? .rotateRight : nil
        case "R": return media == .image ? .rotateLeft : nil
        case "l", "k": return media == .image ? .next : nil
        case "h", "j": return media == .image ? .previous : nil
        case "i": return media.trims ? .markIn : nil
        case "o": return media.trims ? .markOut : nil
        case "/": return media == .pdf ? .find : nil
        case "n": return media == .pdf ? .findNext : nil
        case "N": return media == .pdf ? .findPrevious : nil
        default: return nil
        }
    }
}

/// Omacut: the In / Out points of a clip, in seconds, kept inside the media and at least `minimum` long.
struct TrimRange: Equatable {
    static let minimum: Double = 0.1

    /// The time under a finger at `x` on the trim track (the handle's centre sits under the finger), clamped to the clip.
    static func seconds(atTrackX x: Double, trackWidth: Double, handle: Double, duration: Double) -> Double {
        let usable = max(1, trackWidth - handle)
        return min(1, max(0, (x - handle / 2) / usable)) * max(0, duration)
    }
    private(set) var duration: Double
    private(set) var start: Double
    private(set) var end: Double

    init(duration: Double) {
        let d = duration.isFinite ? max(0, duration) : 0
        self.duration = d; start = 0; end = d
    }
    var length: Double { max(0, end - start) }
    /// A clip can be exported once it is shorter than the whole and long enough.
    var isTrimmed: Bool { duration > 0 && (start > 0 || end < duration) && length >= Self.minimum - 1e-9 }

    mutating func setIn(_ t: Double) { start = min(max(0, t.isFinite ? t : 0), max(0, end - Self.minimum)) }
    mutating func setOut(_ t: Double) { end = max(min(duration, t.isFinite ? t : duration), min(duration, start + Self.minimum)) }
    mutating func reset() { start = 0; end = duration }
    /// Handle positions as fractions of the bar, 0...1.
    var fractions: (start: Double, end: Double) { duration > 0 ? (start / duration, end / duration) : (0, 1) }

    /// "1:05.3", or "1:02:03.0" past an hour.
    static func clock(_ t: Double) -> String {
        let s = max(0, t.isFinite ? t : 0)
        let tenths = Int((s * 10).rounded())
        let h = tenths / 36000, m = (tenths / 600) % 60, sec = (tenths / 10) % 60, d = tenths % 10
        return h > 0 ? String(format: "%d:%02d:%02d.%d", h, m, sec, d) : String(format: "%d:%02d.%d", m, sec, d)
    }
}

/// New files the Viewer writes never overwrite anything: "Name (signed).pdf", "Name (trim).mp4", then " (2)" and on.
enum ViewerOutput {
    static func signedName(for source: String, taken: Set<String>) -> String {
        FileNaming.unique(FileNaming.split(FilePath.name(source)).stem + " (signed).pdf", taken: taken)
    }
    /// A cut is an MP4 (audio-only media becomes an M4A, the MPEG-4 audio file).
    static func trimmedName(for source: String, taken: Set<String>, audioOnly: Bool = false) -> String {
        FileNaming.unique(FileNaming.split(FilePath.name(source)).stem + " (trim)." + (audioOnly ? "m4a" : "mp4"), taken: taken)
    }
    /// A signed copy goes beside a local original, else into Shared (a file from a host or another app).
    static func signedFolder(for source: String, local: Bool, shared: String) -> String {
        local ? FilePath.parent(source) : shared
    }
}

/// A signature drawn over a PDF page and converted into the page's own space (PDF points, origin bottom-left, offset
/// by the media box origin) becomes a rect in a top-left drawing context the size of the media box.
enum SignaturePlacement {
    static func drawingRect(pageRect r: CGRect, mediaBox box: CGRect) -> CGRect {
        CGRect(x: r.minX - box.minX, y: box.height - (r.maxY - box.minY), width: r.width, height: r.height)
    }
}

/// A Viewer tile's address: a file inside Documents is kept relative to it (the app's container path changes on
/// reinstall), anything else as its absolute path.
enum ViewerAddress {
    static func address(for path: String, documents: String) -> String {
        let p = FilePath.normalized(path), d = FilePath.normalized(documents)
        return FilePath.contains(d, p) && p != d ? String(p.dropFirst(d.count + 1)) : p
    }
    static func path(for address: String, documents: String) -> String {
        address.hasPrefix("/") ? FilePath.normalized(address) : FilePath.join(documents, address)
    }
    /// Files under Documents are "local": a signed copy or a cut goes beside them; anything else goes to Shared.
    static func isLocal(_ path: String, documents: String) -> Bool {
        FilePath.contains(FilePath.normalized(documents), FilePath.normalized(path))
    }
}

// MARK: - Hype: a Markdown note shown as slides

/// A note split into slides at every `---` line (outside code fences). Empty slides are dropped.
enum MarkdownSlides {
    static func split(_ markdown: String) -> [String] {
        var slides: [String] = [], current: [String] = [], fence: String?
        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if line.hasPrefix(f) { fence = nil }
            } else if line.hasPrefix("```") || line.hasPrefix("~~~") {
                fence = String(line.prefix(3))
            } else if isRule(line) {
                slides.append(current.joined(separator: "\n")); current = []; continue
            }
            current.append(raw)
        }
        slides.append(current.joined(separator: "\n"))
        return slides.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    /// `---` (or longer), and nothing else on the line.
    static func isRule(_ line: String) -> Bool { line.count >= 3 && line.allSatisfy { $0 == "-" } }

    /// What a slide is made of, line by line.
    enum Block: Equatable {
        case heading(Int, String), bullet(String), numbered(String, String), quote(String), code(String), paragraph(String)
    }
    static func blocks(_ slide: String) -> [Block] {
        var out: [Block] = [], code: [String]?, paragraph: [String] = []
        func flush() { if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] } }
        for raw in slide.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if var lines = code {
                if line.hasPrefix("```") || line.hasPrefix("~~~") { out.append(.code(lines.joined(separator: "\n"))); code = nil }
                else { lines.append(raw); code = lines }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") { flush(); code = []; continue }
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                let level = line.prefix { $0 == "#" }.count
                let text = line.dropFirst(level)
                if level <= 6, text.isEmpty || text.hasPrefix(" ") {
                    flush(); out.append(.heading(level, text.trimmingCharacters(in: .whitespaces))); continue
                }
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                flush(); out.append(.bullet(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))); continue
            }
            if let dot = line.firstIndex(where: { $0 == "." || $0 == ")" }), dot != line.startIndex,
               line[..<dot].allSatisfy(\.isNumber), line[line.index(after: dot)...].hasPrefix(" ") {
                flush(); out.append(.numbered(String(line[..<dot]), String(line[line.index(after: dot)...]).trimmingCharacters(in: .whitespaces))); continue
            }
            if line.hasPrefix(">") { flush(); out.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))); continue }
            paragraph.append(line)
        }
        if let lines = code { out.append(.code(lines.joined(separator: "\n"))) }
        flush()
        return out
    }
}

/// The slide show itself: which slide is up, and the keys that move it.
struct SlideDeck: Equatable {
    enum Key: Equatable { case next, previous, first, last, close }
    let slides: [String]
    private(set) var index = 0
    init(markdown: String) { slides = MarkdownSlides.split(markdown) }
    var isEmpty: Bool { slides.isEmpty }
    var current: String { slides.indices.contains(index) ? slides[index] : "" }
    /// "3 / 12".
    var counter: String { slides.isEmpty ? "" : "\(index + 1) / \(slides.count)" }
    /// Applies `key`; false for `.close` (the deck ends) or an unknown key.
    @discardableResult mutating func apply(_ key: Key) -> Bool {
        switch key {
        case .next: index = min(max(0, slides.count - 1), index + 1)
        case .previous: index = max(0, index - 1)
        case .first: index = 0
        case .last: index = max(0, slides.count - 1)
        case .close: return false
        }
        return true
    }
    /// Left / Right / Space / Esc (plus Page Up/Down, Home/End and Shift+Space back), as named keys.
    static func key(named: String, shift: Bool = false) -> Key? {
        switch named {
        case "right", "down", "pagedown", "return": return .next
        case "space": return shift ? .previous : .next
        case "left", "up", "pageup", "backspace": return .previous
        case "home": return .first
        case "end": return .last
        case "escape": return .close
        default: return nil
        }
    }
}
