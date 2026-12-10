import Foundation

/// Who may read `/v1/state` and `/v1/screen` without the bearer token when `control.allowMeshReadOnly` is on:
/// the device itself (loopback) and private mesh-VPN peers (the RFC 6598 shared range 100.64.0.0/10 and the
/// fd7a:115c:a1e0::/48 unique-local prefix), judged only from the socket's peer address. Forwarding headers are
/// never read.
enum ControlPeer {
    /// Headers a browser or a public relay adds; any of them refuses the tokenless read.
    static func isBrowserOrRelayed(_ headers: [String: String]) -> Bool {
        headers.keys.contains { name in
            let n = name.trimmingCharacters(in: .whitespaces).lowercased()
            return n == "origin" || n == "referer" || n.hasPrefix("sec-fetch-") || n == "tailscale-funnel-request"
        }
    }

    static func isLoopbackOrMesh(_ address: String?) -> Bool {
        guard let raw = address?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return false }
        let text = raw.hasPrefix("[") && raw.hasSuffix("]") ? String(raw.dropFirst().dropLast()) : raw
        if let v4 = ipv4(text) { return allows(v4) }
        guard let v6 = ipv6(text) else { return false }
        // ::ffff:a.b.c.d is an IPv4 peer on a dual-stack socket.
        if v6[0..<10].allSatisfy({ $0 == 0 }) && v6[10] == 0xff && v6[11] == 0xff { return allows(Array(v6[12..<16])) }
        if v6[0..<15].allSatisfy({ $0 == 0 }) && v6[15] == 1 { return true }                 // ::1
        return v6[0] == 0xfd && v6[1] == 0x7a && v6[2] == 0x11 && v6[3] == 0x5c && v6[4] == 0xa1 && v6[5] == 0xe0
    }

    private static func allows(_ v4: [UInt8]) -> Bool {
        if v4[0] == 127 { return true }                                   // 127.0.0.0/8
        return v4[0] == 100 && (v4[1] & 0xC0) == 64                       // 100.64.0.0/10
    }

    private static func ipv4(_ text: String) -> [UInt8]? {
        var addr = in_addr()
        guard text.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    private static func ipv6(_ text: String) -> [UInt8]? {
        var addr = in6_addr()
        guard text.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }
}

/// `GET /v1/screen` options.
struct ControlScreenQuery: Equatable, Sendable {
    enum Format: String, Sendable { case auto, png, jpeg }
    static let defaultMaxWidth = 1920
    /// Past this many PNG bytes, `auto` sends JPEG instead.
    static let autoJPEGThreshold = 700 * 1024
    static let jpegQuality = 0.85

    /// 1-based; nil is the front workspace.
    var tab: Int?
    var window: String?
    var maxWidth = defaultMaxWidth
    var format = Format.auto

    struct BadParameter: Error, Equatable { var message: String }

    /// Parses the query string; the error names the bad parameter.
    static func parse(_ query: String) -> Result<ControlScreenQuery, BadParameter> {
        var out = ControlScreenQuery()
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let raw = parts.count > 1 ? String(parts[1]) : ""
            let value = (raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw)
            switch key {
            case "tab", "workspace":
                guard let n = Int(value) else { return .failure(BadParameter(message: "\(key) must be a whole number")) }
                out.tab = n
            case "window":
                let w = value.trimmingCharacters(in: .whitespaces)
                out.window = w.isEmpty ? nil : w
            case "max_width":
                guard let n = Int(value), n >= 0 else { return .failure(BadParameter(message: "max_width must be 0 or more")) }
                out.maxWidth = n
            case "format":
                guard let f = Format(rawValue: value.lowercased() == "jpg" ? "jpeg" : value.lowercased()) else {
                    return .failure(BadParameter(message: "format must be auto, png or jpeg"))
                }
                out.format = f
            default: continue
            }
        }
        return .success(out)
    }

    /// Size after the `max_width` cap, kept in proportion; never upscaled.
    func fitted(width: Int, height: Int) -> (width: Int, height: Int) {
        guard maxWidth > 0, width > maxWidth, width > 0 else { return (width, height) }
        let h = max(1, Int((Double(height) * Double(maxWidth) / Double(width)).rounded()))
        return (maxWidth, h)
    }

    /// The format actually sent, given the PNG's size (auto turns large PNGs into JPEG).
    func resolved(pngBytes: Int) -> Format {
        switch format {
        case .auto: return pngBytes > Self.autoJPEGThreshold ? .jpeg : .png
        case .png, .jpeg: return format
        }
    }
}

/// `GET /v1/state`: the shell as a compositor-style tree. Workspace ids are 1-based. A private tile's title is "".
struct ControlSightState: Sendable {
    struct Monitor: Sendable { var name: String; var width: Int; var height: Int; var scale: Int; var focused: Bool; var workspace: Int }
    struct Window: Sendable {
        var kind: String; var title: String; var id: String; var isPrivate: Bool
        var focused = false
        var floating = false
        var incognito = false
        /// A web tile's address (never sent for a private or incognito tile).
        var url: String?
        /// A Files or Viewer tile's place, Documents shown as `~`.
        var path: String?
        /// A terminal's host name from the config.
        var host: String?
        /// Window points: x, y, width, height.
        var bounds: CGRect?
    }
    /// The config's hosts and apps (no secrets) and the bar and dock; nil leaves them out.
    struct Setup: @unchecked Sendable {
        var hosts: [[String: Any]] = []
        var webApps: [[String: Any]] = []
        var tuiApps: [[String: Any]] = []
        var guiApps: [[String: Any]] = []
        var bar: [String: Any] = [:]
        var dock: [String: Any] = [:]
    }
    struct Space: Sendable { var id: Int; var monitor: String; var windows: [Window] }

    var host: String
    var locked: Bool
    var active: Int
    var monitors: [Monitor]
    var spaces: [Space]
    var setup: Setup? = nil

    /// Batch B P2: while locked no window title leaves the iPad (a page or note title can be private); kinds and ids stay.
    var json: [String: Any] {
        let shown = spaces.filter { !$0.windows.isEmpty || $0.id == active }.sorted { $0.id < $1.id }
        var out: [String: Any] = [
            "ok": true,
            "host": host,
            "compositor": "opad",
            "locked": locked,
            "active_workspace": active,
            "monitors": monitors.map { ["name": $0.name, "width": $0.width, "height": $0.height, "scale": $0.scale,
                                        "focused": $0.focused, "workspace": $0.workspace] as [String: Any] },
            "workspaces": shown.map { space in
                ["id": space.id, "name": String(space.id), "visible": space.id == active, "monitor": space.monitor,
                 "windows": space.windows.map(windowJSON)] as [String: Any]
            }
        ]
        if let setup {
            out["hosts"] = setup.hosts; out["webApps"] = setup.webApps; out["tuiApps"] = setup.tuiApps
            out["guiApps"] = setup.guiApps; out["bar"] = setup.bar; out["dock"] = setup.dock
        }
        return out
    }

    /// One window. `class`, `title` and `address` are the original keys; a private tile (or any tile while locked)
    /// gives no title, address, path or host.
    func windowJSON(_ w: Window) -> [String: Any] {
        let hidden = w.isPrivate || locked
        var o: [String: Any] = ["class": w.kind, "title": hidden ? "" : w.title, "address": w.id,
                                "id": w.id, "kind": w.kind, "focused": w.focused, "floating": w.floating,
                                "incognito": w.incognito, "private": w.isPrivate]
        o["url"] = hidden || w.incognito ? NSNull() : (w.url ?? NSNull())
        o["path"] = hidden ? NSNull() : (w.path ?? NSNull())
        o["host"] = hidden ? NSNull() : (w.host ?? NSNull())
        if let b = w.bounds {
            func r(_ v: CGFloat) -> Double { (Double(v) * 10).rounded() / 10 }
            o["bounds"] = ["x": r(b.minX), "y": r(b.minY), "width": r(b.width), "height": r(b.height)]
        } else {
            o["bounds"] = NSNull()
        }
        return o
    }
}

/// What the shell answers a `/v1/screen` request with.
enum ControlSightResult: Sendable {
    enum Mode: String, Sendable { case monitor, window, workspaceComposite = "workspace-composite" }
    case image(data: Data, mime: String, workspace: Int, mode: Mode, width: Int, height: Int)
    case locked
    case notFound(String, hint: [Int])
    case privateWindow
    case unavailable(String)

    func response(host: String) -> HTTPResponse {
        switch self {
        case let .image(data, mime, workspace, mode, width, height):
            return HTTPResponse(status: 200, headers: ["Content-Type": mime, "Cache-Control": "no-store",
                                                       "X-OPad-Host": ControlSightResult.headerSafe(host),
                                                       "X-OPad-Workspace": String(workspace), "X-OPad-Mode": mode.rawValue,
                                                       "X-OPad-Size": "\(width)x\(height)"], body: data)
        case .locked: return .json(423, ["ok": false, "error": "locked"])
        case let .notFound(message, hint): return .json(404, ["ok": false, "error": message, "hint": hint])
        case .privateWindow: return .json(403, ["ok": false, "error": "private window"])
        case let .unavailable(message): return .json(503, ["ok": false, "error": message])
        }
    }

    /// A header value: printable ASCII only.
    static func headerSafe(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7f }.prefix(128).map(Character.init))
    }
}
