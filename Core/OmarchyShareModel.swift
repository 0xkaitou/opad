import CoreGraphics
import Foundation

/// Open Garden Magic Drop (:8488) HTTP wire protocol helpers — pure Swift, zero UIKit, zero personal defaults.
enum MagicDropProtocol {
    static let defaultPort = 8488
    static let discoveryPort = 8489
    static let csrfHeader = "X-Open-Garden"
    static let csrfValue = "1"
    static let filenameHeader = "X-Drop-Filename"

    struct PeerInfo: Equatable, Identifiable, Sendable {
        var id: String { url.lowercased() }
        let name: String
        let address: String
        let url: String
        let os: String
        let isSelf: Bool
    }

    struct DropReceipt: Equatable, Sendable {
        let saved: String
        let path: String
        let size: Int64
        let sha256: String
        let to: String
    }

    static func normalizedBaseURL(host: String, port: Int = defaultPort) -> String? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        if trimmed.contains(":") && !trimmed.hasPrefix("[") {
            // Bare IPv6 literal vs host:port
            if trimmed.filter({ $0 == ":" }).count > 1 {
                return "http://[\(trimmed)]:\(port)"
            }
            return "http://\(trimmed)"
        }
        return "http://\(trimmed):\(port)"
    }

    static func devicesRequest(host: String, port: Int = defaultPort) -> URLRequest? {
        guard let base = normalizedBaseURL(host: host, port: port),
              let url = URL(string: base + "/v1/devices") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 2.5)
        req.httpMethod = "GET"
        req.setValue(csrfValue, forHTTPHeaderField: csrfHeader)
        return req
    }

    static func healthRequest(baseURL: String) -> URLRequest? {
        guard let base = normalizedBaseURL(host: baseURL),
              let url = URL(string: base + "/v1/health") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 2.0)
        req.httpMethod = "GET"
        req.setValue(csrfValue, forHTTPHeaderField: csrfHeader)
        return req
    }

    static func dropRequest(baseURL: String, filename: String, contentLength: Int64? = nil) -> URLRequest? {
        guard let base = normalizedBaseURL(host: baseURL),
              var comps = URLComponents(string: base + "/v1/drop") else { return nil }
        comps.queryItems = [URLQueryItem(name: "name", value: filename)]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue(csrfValue, forHTTPHeaderField: csrfHeader)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(filename, forHTTPHeaderField: filenameHeader)
        if let contentLength, contentLength > 0 {
            req.setValue(String(contentLength), forHTTPHeaderField: "Content-Length")
        }
        return req
    }

    static func parseDevicesJSON(_ data: Data) -> [PeerInfo] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["devices"] as? [[String: Any]] else { return [] }
        return list.compactMap { entry in
            guard let name = entry["name"] as? String, !name.isEmpty,
                  let address = entry["address"] as? String, !address.isEmpty else { return nil }
            let url = (entry["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "http://\(address):\(defaultPort)"
            let os = (entry["os"] as? String) ?? "unknown"
            let isSelf = (entry["self"] as? Bool) ?? false
            return PeerInfo(name: name, address: address, url: url, os: os, isSelf: isSelf)
        }
    }

    static func parseDropReceipt(_ data: Data) -> DropReceipt? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["status"] as? String) == "saved",
              let saved = obj["saved"] as? String, !saved.isEmpty else { return nil }
        let path = (obj["path"] as? String) ?? saved
        let size = (obj["size"] as? NSNumber)?.int64Value ?? 0
        let sha256 = (obj["sha256"] as? String) ?? ""
        let to = (obj["to"] as? String) ?? ""
        return DropReceipt(saved: saved, path: path, size: size, sha256: sha256, to: to)
    }

    /// True when `address` is in the Tailscale CGNAT range (100.64.0.0/10) or a `.ts.net` hostname.
    static func routeLabel(for address: String) -> String {
        let lower = address.lowercased()
        if lower.hasSuffix(".ts.net") { return "Tailscale" }
        let parts = lower.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) {
            return "Tailscale"
        }
        return "Wi-Fi"
    }
}

/// One deduplicated target device row in OPad's anchored Share popover.
struct ShareDeviceDestination: Equatable, Identifiable, Sendable {
    enum Route: Equatable, Sendable {
        case magicDrop(baseURL: String, transport: String)
        case sftp(hostID: String)
    }

    let id: String
    let name: String
    let address: String
    let os: String
    let route: Route
    let reachable: Bool
    /// Matching SFTP host ID when the same machine is also configured as an SSH/SFTP host.
    let sftpHostID: String?

    var detailLabel: String {
        if !reachable { return "Offline" }
        switch route {
        case .magicDrop(_, let transport): return transport
        case .sftp: return "SFTP"
        }
    }

    /// Merges live Magic Drop peers and configured SFTP hosts into one deduplicated, stable device list.
    /// Prefers verified Magic Drop (:8488) routes when a machine appears in both lists.
    static func merge(
        magicDropPeers: [MagicDropProtocol.PeerInfo],
        sftpHosts: [Host],
        selfAddresses: Set<String> = []
    ) -> [ShareDeviceDestination] {
        var result: [ShareDeviceDestination] = []
        var seenAddresses = Set<String>()
        var seenNames = Set<String>()

        let sftpByAddr: [String: Host] = Dictionary(
            sftpHosts.map { ($0.hostname.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let sftpByName: [String: Host] = Dictionary(
            sftpHosts.map { ($0.name.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for peer in magicDropPeers {
            let addrKey = peer.address.lowercased()
            let nameKey = peer.name.lowercased()
            if selfAddresses.contains(addrKey) { continue }
            if seenAddresses.contains(addrKey) || seenNames.contains(nameKey) { continue }
            let matchedHost = sftpByAddr[addrKey] ?? sftpByName[nameKey]
            let displayName = matchedHost?.name ?? peer.name
            let transport = MagicDropProtocol.routeLabel(for: peer.address)
            result.append(ShareDeviceDestination(
                id: "drop:\(addrKey)",
                name: displayName,
                address: peer.address,
                os: peer.os,
                route: .magicDrop(baseURL: peer.url, transport: transport),
                reachable: true,
                sftpHostID: matchedHost?.id
            ))
            seenAddresses.insert(addrKey)
            seenNames.insert(nameKey)
            seenNames.insert(displayName.lowercased())
        }

        for host in sftpHosts {
            let addrKey = host.hostname.lowercased()
            let nameKey = host.name.lowercased()
            if seenAddresses.contains(addrKey) || seenNames.contains(nameKey) { continue }
            result.append(ShareDeviceDestination(
                id: "sftp:\(host.id)",
                name: host.name,
                address: host.hostname,
                os: "linux",
                route: .sftp(hostID: host.id),
                reachable: true,
                sftpHostID: host.id
            ))
            seenAddresses.insert(addrKey)
            seenNames.insert(nameKey)
        }

        return result
    }
}

/// Summary strings for 1 or N selected items in the Share popover header.
enum SharePayloadSummary {
    struct Descriptor: Equatable, Sendable {
        let name: String
        let isDirectory: Bool
        let size: Int64?
    }

    static func title(for items: [Descriptor]) -> String {
        guard !items.isEmpty else { return "Nothing selected" }
        if items.count == 1 { return items[0].name }
        let hasDir = items.contains(where: \.isDirectory)
        return "\(items.count) \(hasDir ? "items" : "files")"
    }

    static func totalBytes(for items: [Descriptor]) -> Int64 {
        items.reduce(0) { $0 + max(0, $1.size ?? 0) }
    }

    static func subtitle(for items: [Descriptor], mode: String) -> String {
        let total = totalBytes(for: items)
        if total > 0 {
            return "\(FileSizeText.text(total)) · \(mode)"
        }
        return mode
    }
}

/// Anchored popover placement for Option A: beside the clicked file/button, flipping left or sliding up inside `stage`,
/// or centered if the tile is narrower than `narrowThreshold` or `anchor` is nil.
enum SharePopoverLayout {
    static let preferredWidth: CGFloat = 300
    static let narrowThreshold: CGFloat = 360
    static let edgeInset: CGFloat = 8

    static func width(in stageWidth: CGFloat) -> CGFloat {
        max(220, min(preferredWidth, stageWidth - edgeInset * 2))
    }

    static func origin(anchor: CGPoint?, cardSize: CGSize, stage: CGRect) -> CGPoint {
        guard let anchor, stage.width >= narrowThreshold else {
            let cx = stage.minX + max(edgeInset, (stage.width - cardSize.width) / 2)
            let cy = stage.minY + max(edgeInset, (stage.height - cardSize.height) / 2)
            return CGPoint(x: cx, y: cy)
        }
        let maxX = max(stage.minX + edgeInset, stage.maxX - cardSize.width - edgeInset)
        let maxY = max(stage.minY + edgeInset, stage.maxY - cardSize.height - edgeInset)

        // Prefer placing just to the right of the click; flip left when near the right edge.
        var x = anchor.x + 8
        if x > maxX {
            let flipped = anchor.x - cardSize.width - 8
            x = flipped >= stage.minX + edgeInset ? flipped : maxX
        }
        x = max(stage.minX + edgeInset, min(x, maxX))

        let y = max(stage.minY + edgeInset, min(anchor.y, maxY))
        return CGPoint(x: x, y: y)
    }
}

/// WCAG-legible highlight helper matching Astra 6.3's 24-theme Share preview:
/// uses `accent` when contrast(accent, bg) >= 4.5, otherwise falls back to `fg`.
enum ShareLegibility {
    static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    static func contrastRatio(lum1: Double, lum2: Double) -> Double {
        let hi = max(lum1, lum2)
        let lo = min(lum1, lum2)
        return (hi + 0.05) / (lo + 0.05)
    }

    static func prefersForegroundOverAccent(
        accent: (r: Double, g: Double, b: Double),
        background: (r: Double, g: Double, b: Double)
    ) -> Bool {
        let la = relativeLuminance(r: accent.r, g: accent.g, b: accent.b)
        let lb = relativeLuminance(r: background.r, g: background.g, b: background.b)
        return contrastRatio(lum1: la, lum2: lb) < 4.5
    }
}

/// Pure HTTP router for OPad's local 5-minute download-only Guest Drop session.
/// Serves a minimal offline HTML page at `/guest/<token>` and streams files at `/guest/<token>/download/<index>`.
struct GuestDropRouter: Sendable {
    struct Entry: Equatable, Sendable {
        let name: String
        let url: URL
        let size: Int64
    }

    enum Event: Equatable, Sendable {
        case pageOpened
        case fileDownloaded(String)
    }

    let token: String
    let entries: [Entry]
    let expiresAt: Date
    let onEvent: (@Sendable (Event) -> Void)?

    init(token: String, entries: [Entry], expiresAt: Date, onEvent: (@Sendable (Event) -> Void)? = nil) {
        self.token = token
        self.entries = entries
        self.expiresAt = expiresAt
        self.onEvent = onEvent
    }

    static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 12)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func guestURL(host: String, port: UInt16, token: String) -> String {
        "http://\(host):\(port)/guest/\(token)"
    }

    func handle(_ request: HTTPRequest, now: Date = Date()) -> HTTPResponse {
        guard request.method == "GET" || request.method == "HEAD" else {
            return HTTPResponse(status: 405, headers: ["Content-Type": "text/plain; charset=utf-8", "Allow": "GET, HEAD"], body: Data("Method not allowed".utf8))
        }
        guard now < expiresAt else {
            return HTTPResponse(status: 410, headers: ["Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store"], body: Data("Link expired".utf8))
        }
        let pathOnly = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        let parts = pathOnly.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == "guest", constantTimeEqual(parts[1], token) else {
            return HTTPResponse(status: 404, headers: ["Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store"], body: Data("Not found".utf8))
        }

        if parts.count == 2 {
            onEvent?(.pageOpened)
            return htmlPage()
        }

        if parts.count == 3 || parts.count == 4, parts[2] == "download" {
            let index = parts.count == 4 ? (Int(parts[3]) ?? -1) : 0
            guard entries.indices.contains(index) else {
                return HTTPResponse(status: 404, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data("Not found".utf8))
            }
            let entry = entries[index]
            guard let data = try? Data(contentsOf: entry.url) else {
                return HTTPResponse(status: 404, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data("File unavailable".utf8))
            }
            if request.method == "GET" { onEvent?(.fileDownloaded(entry.name)) }
            let safeName = entry.name.replacingOccurrences(of: "\"", with: "_")
            return HTTPResponse(
                status: 200,
                headers: [
                    "Content-Type": mimeType(for: entry.name),
                    "Content-Disposition": "attachment; filename=\"\(safeName)\"",
                    "Cache-Control": "no-store"
                ],
                body: data
            )
        }

        return HTTPResponse(status: 404, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data("Not found".utf8))
    }

    private func htmlPage() -> HTTPResponse {
        let rows = entries.enumerated().map { idx, entry -> String in
            let esc = htmlEscape(entry.name)
            let size = FileSizeText.text(entry.size)
            return """
            <div class="row">
              <div class="meta"><b>\(esc)</b><span>\(size)</span></div>
              <a class="btn" href="/guest/\(token)/download/\(idx)" download="\(esc)">Download</a>
            </div>
            """
        }.joined(separator: "\n")

        let title = entries.count == 1 ? htmlEscape(entries[0].name) : "\(entries.count) files"
        let html = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>OPad Guest Drop · \(title)</title>
        <style>
        *{box-sizing:border-box}body{margin:0;padding:24px 16px;background:#101211;color:#f2f2ea;font:15px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace}
        .card{max-width:460px;margin:0 auto;border:1px solid #7aa2f7;background:#1a1b26;padding:16px}
        h1{margin:0 0 6px;font-size:16px;color:#7aa2f7}p{margin:0 0 14px;font-size:12px;color:#a9b1d6}
        .row{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:10px 0;border-top:1px solid rgba(169,177,214,.24)}
        .meta{min-width:0}.meta b{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.meta span{font-size:12px;color:#a9b1d6}
        .btn{flex:none;padding:8px 14px;border:1px solid #7aa2f7;color:#7aa2f7;text-decoration:none;font-weight:600}
        </style></head><body><div class="card"><h1>OPad Guest Drop</h1><p>Download-only temporary link</p>\(rows)</div></body></html>
        """
        return HTTPResponse(
            status: 200,
            headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Cache-Control": "no-store"
            ],
            body: Data(html.utf8)
        )
    }

    private func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func mimeType(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic", "heif": return "image/heic"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "pdf": return "application/pdf"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "txt", "md", "json", "swift", "py": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    private func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in ab.indices { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }
}
