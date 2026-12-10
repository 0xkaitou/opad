import Foundation

/// The community filter lists Shields downloads on the device (Brave's default set plus cookie notices and
/// annoyances). None of their text is in this repository: each list is fetched from its publisher, converted by
/// `AdblockListParser` and compiled locally, and stays under its own licence.
struct FilterListSource: Equatable, Sendable {
    var id: String
    var name: String
    var url: URL
    var license: String
    var homepage: String
}

enum FilterListCatalog {
    static let refreshInterval: TimeInterval = 7 * 24 * 3600

    static let sources: [FilterListSource] = [
        .init(id: "easylist", name: "EasyList", url: URL(string: "https://easylist.to/easylist/easylist.txt")!,
              license: "GPLv3 / CC BY-SA 3.0", homepage: "https://easylist.to"),
        .init(id: "easyprivacy", name: "EasyPrivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!,
              license: "GPLv3 / CC BY-SA 3.0", homepage: "https://easylist.to"),
        .init(id: "ublock-filters", name: "uBlock filters", url: URL(string: "https://ublockorigin.github.io/uAssets/filters/filters.txt")!,
              license: "GPLv3", homepage: "https://github.com/uBlockOrigin/uAssets"),
        .init(id: "ublock-privacy", name: "uBlock filters – Privacy", url: URL(string: "https://ublockorigin.github.io/uAssets/filters/privacy.txt")!,
              license: "GPLv3", homepage: "https://github.com/uBlockOrigin/uAssets"),
        .init(id: "ublock-badware", name: "uBlock filters – Badware risks", url: URL(string: "https://ublockorigin.github.io/uAssets/filters/badware.txt")!,
              license: "GPLv3", homepage: "https://github.com/uBlockOrigin/uAssets"),
        .init(id: "ublock-unbreak", name: "uBlock filters – Unbreak", url: URL(string: "https://ublockorigin.github.io/uAssets/filters/unbreak.txt")!,
              license: "GPLv3", homepage: "https://github.com/uBlockOrigin/uAssets"),
        .init(id: "peter-lowe", name: "Peter Lowe’s Ad and tracking server list",
              url: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext")!,
              license: "Free for personal use (pgl.yoyo.org)", homepage: "https://pgl.yoyo.org/adservers/"),
        .init(id: "fanboy-cookie", name: "EasyList Cookie List", url: URL(string: "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt")!,
              license: "GPLv3 / CC BY-SA 3.0", homepage: "https://easylist.to"),
        .init(id: "fanboy-annoyance", name: "Fanboy’s Annoyance List", url: URL(string: "https://secure.fanboy.co.nz/fanboy-annoyance.txt")!,
              license: "CC BY 3.0", homepage: "https://easylist.to"),
    ]

    /// `!#include` targets are resolved next to the list that names them, and only there (never another host).
    static func includeURL(_ file: String, relativeTo base: URL) -> URL? {
        guard !file.contains("://"), !file.hasPrefix("/"), !file.contains(".."),
              let url = URL(string: file, relativeTo: base)?.absoluteURL, url.host == base.host else { return nil }
        return url
    }

    /// Stable id for a compiled set: changes whenever any list text or the converter version changes.
    static func fingerprint(_ texts: [String], version: Int = AdblockListParser.version) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "v\(version)".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        for text in texts {
            for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            hash = (hash ^ 0xff) &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
