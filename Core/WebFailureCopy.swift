import Foundation

/// What a web tile says when a page cannot load: one Nerd glyph, a short headline and the next step. Plain copy, no
/// raw `NSURLError` jargon, so an offline iPad or a mistyped address reads as clearly as stock Omarchy's notices.
struct WebFailureCopy: Equatable {
    var glyph: String
    var title: String
    var detail: String

    static func forError(code: Int, host: String, description: String) -> WebFailureCopy {
        switch code {
        case -1009, -1020, -1018: // not connected, data not allowed, roaming off
            return .init(glyph: BarGlyph.wifiOff, title: "Offline",
                         detail: "This iPad has no internet route. Join Wi-Fi, then Reload.")
        case -1003, -1004, -1001, -1005: // host not found, can't connect, timed out, connection lost
            return .init(glyph: BarGlyph.web, title: "Can't reach \(host)",
                         detail: "The host did not answer. Check the address, VPN or tunnel, then Reload.")
        case -1000, -1002: // bad URL, unsupported URL
            return invalidAddress(host)
        case -1200, -1201, -1202, -1203, -1204, -1205, -1206:
            return .init(glyph: BarGlyph.alertCircle, title: "Insecure connection to \(host)",
                         detail: "The certificate was not trusted, so the page was not opened.")
        default:
            return .init(glyph: BarGlyph.alertCircle, title: "Could not load \(host)", detail: "\(description) (\(code))")
        }
    }

    static func invalidAddress(_ raw: String) -> WebFailureCopy {
        .init(glyph: BarGlyph.alertCircle, title: "Not a web address",
              detail: "'\(raw)' is not an http or https address. Try example.com or https://host:port.")
    }
}
