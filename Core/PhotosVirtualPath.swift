import Foundation

/// Pure virtual path grammar for mounting the iPad Photos library (Camera Roll) inside Folio Files
/// (`PhotosFilesBackend`), using sentinel host `PhotosVirtualPath.hostID`.
enum PhotosVirtualPath {
    static let hostID = "__opad_photos__"
    static let displayName = "Photos"

    enum SmartFolder: String, CaseIterable, Sendable {
        case recents = "Recents"
        case screenshots = "Screenshots"
        case videos = "Videos"
        case favorites = "Favorites"
        case albums = "Albums"

        var path: String { "/" + rawValue }
    }

    enum Target: Equatable, Sendable {
        case root
        case smart(SmartFolder)
        case albumsRoot
        case album(name: String)
        case asset(folderPath: String, filename: String)
    }

    static func isPhotos(_ location: FileLocation?) -> Bool {
        location?.host == hostID
    }

    static func defaultLocation() -> FileLocation {
        FileLocation(host: hostID, root: "/", path: SmartFolder.recents.path)
    }

    static func parse(_ raw: String) -> Target {
        let norm = FilePath.normalized(raw)
        if norm == "/" || norm.isEmpty { return .root }
        let parts = norm.split(separator: "/").map(String.init)
        guard let first = parts.first else { return .root }
        if parts.count == 1 {
            if first == SmartFolder.albums.rawValue { return .albumsRoot }
            if let smart = SmartFolder(rawValue: first) { return .smart(smart) }
            return .asset(folderPath: "/", filename: first)
        }
        if first == SmartFolder.albums.rawValue {
            if parts.count == 2 { return .album(name: parts[1]) }
            let folder = "/" + parts.prefix(2).joined(separator: "/")
            return .asset(folderPath: folder, filename: parts.dropFirst(2).joined(separator: "/"))
        }
        let folder = "/" + parts.dropLast().joined(separator: "/")
        return .asset(folderPath: folder, filename: parts.last ?? "")
    }

    /// Sanitizes an album title or asset filename into a safe single path component (no slashes or control chars).
    static func safeComponent(_ raw: String, fallback: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .filter { $0 != "\0" && !$0.isNewline }
        return cleaned.isEmpty ? fallback : cleaned
    }

    /// Normalizes HEIC/HEIF extension to `.jpg` when exporting for universal web/host compatibility.
    static func webCompatibleFilename(_ raw: String, convertHEIC: Bool) -> String {
        let lower = raw.lowercased()
        if convertHEIC && (lower.hasSuffix(".heic") || lower.hasSuffix(".heif")) {
            return String(raw.dropLast(5)) + ".jpg"
        }
        return raw
    }

    static func mimeType(for filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "svg": return "image/svg+xml"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "m4a": return "audio/mp4"
        case "pdf": return "application/pdf"
        case "txt", "md", "log": return "text/plain"
        case "json": return "application/json"
        default: return "application/octet-stream"
        }
    }
}
