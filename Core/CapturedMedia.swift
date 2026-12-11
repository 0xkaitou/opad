import Foundation

/// `capture` block of `omarchy-pad.json`. Every field is optional and nothing is shipped: with no block the card shows
/// every action that applies.
struct CaptureConfig: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The capture card's middle row, in order: any of the `CaptureCardAction` names. Names this capture or config
    /// cannot do are skipped; with none set, all that apply show.
    var actions: [String]?

    /// Captures of the connected host (scroll, recording) are not part of this build.
    var hostEnabled: Bool { false }
    var description: String { "CaptureConfig(actions: \(actions?.joined(separator: ",") ?? "default"))" }
    var debugDescription: String { description }
}

/// One capture waiting in the corner preview: an iPad capture or a file pulled from the host.
struct CapturedMedia: Equatable, Sendable, Identifiable {
    enum Kind: String, Sendable { case image, video }
    let id = UUID()
    var kind: Kind
    var data: Data
    var width: Int?
    var height: Int?
    var name: String
    /// Host name for host captures, nil for an iPad capture.
    var host: String?
    /// Local file URL when saved directly to disk (e.g. `Documents/Captures/recording-*.mp4`).
    var fileURL: URL? = nil

    var mime: String { kind == .image ? "image/png" : "video/mp4" }
    var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        if let width, let height, width > 0, height > 0 { return "\(width)×\(height) · \(size)" }
        return (kind == .video ? "MP4 · " : "PNG · ") + size
    }

    static func fileName(kind: Kind, at date: Date = Date()) -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(secondsFromGMT: 0)
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        return "capture-" + stamp.string(from: date) + (kind == .image ? ".png" : ".mp4")
    }
}
