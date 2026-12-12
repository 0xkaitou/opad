import Foundation

/// `control` block of `omarchy-pad.json`: an opt-in authenticated HTTP command API.
/// The bearer token opens every route from any peer. Without it, only loopback and private mesh peers get in, and
/// only as far as two opt-in switches (both off unless set) allow: `allowMeshReadOnly` opens `GET /v1/state`,
/// `/v1/screen` and `/v1/screenshot`; `allowMeshDrive` opens everything else (tile content and every action).
/// A request from a browser page (Origin, Referer or Sec-Fetch-* headers) is refused on every route.
struct ControlConfig: Codable, Equatable, Sendable {
    var enabled: Bool?
    var port: Int?
    var token: String?
    var allowMeshReadOnly: Bool?
    var allowMeshDrive: Bool?
    var listenPort: UInt16 { UInt16(clamping: min(max(port ?? 8491, 1024), 65535)) }
    var hasToken: Bool { !(token ?? "").isEmpty }
    var meshReads: Bool { allowMeshReadOnly == true }
    var meshDrive: Bool { allowMeshDrive == true }
    var isEnabled: Bool { enabled == true && (hasToken || meshReads || meshDrive) }

    /// What a config change does to a running listener. Only turning it on or off, or a new port, touches the socket;
    /// a token or mesh-read change just swaps the router in place. Stopping and restarting on the same port at once
    /// fails with EADDRINUSE (the old socket is still closing), which left the control API down after a hot reload.
    enum ListenerChange: Equatable, Sendable { case none, stop, start, swapRouter }

    static func listenerChange(from old: ControlConfig, to new: ControlConfig, listening: Bool) -> ListenerChange {
        guard new.isEnabled else { return listening ? .stop : .none }
        guard listening, old.isEnabled, old.listenPort == new.listenPort else { return .start }
        return old == new ? .none : .swapRouter
    }
}

enum ControlCommand: Equatable, Sendable {
    case status
    case switchWorkspace(Int)          // 1...9
    case openURL(String)
    case openWebApp(String)
    case openTerminal(host: String?)
    case sendText(String)
    case toast(String)
    case runPaletteAction(String)
    case wake                          // ends the screensaver like a tap or key (locks afterwards if lock-on-wake is set)
}

extension ControlCommand {
    /// Commands that act on the shell count as user activity, so a scripted run never meets the screensaver mid-way.
    /// Reading the state and posting a toast stay passive: polling `status` must not keep an idle screen awake.
    var countsAsActivity: Bool {
        switch self {
        case .status, .toast: return false
        default: return true
        }
    }
}

enum ControlParseError: Error, Equatable { case notJSON, unknownCommand(String), missing(String), badValue(String) }

extension ControlCommand {
    /// Parses `{"cmd":"switchWorkspace","index":3}` style bodies.
    static func parse(_ body: Data) -> Result<ControlCommand, ControlParseError> {
        guard let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let cmd = o["cmd"] as? String else { return .failure(.notJSON) }
        func str(_ k: String) -> String? { (o[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        switch cmd {
        case "status": return .success(.status)
        case "wake": return .success(.wake)
        case "switchWorkspace":
            guard let i = o["index"] as? Int else { return .failure(.missing("index")) }
            return (1...9).contains(i) ? .success(.switchWorkspace(i)) : .failure(.badValue("index"))
        case "openURL":
            guard let s = str("url") else { return .failure(.missing("url")) }
            guard let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return .failure(.badValue("url")) }
            return .success(.openURL(s))
        case "openWebApp": return str("name").map { .success(.openWebApp($0)) } ?? .failure(.missing("name"))
        case "openTerminal": return .success(.openTerminal(host: str("host")))
        case "sendText": return str("text").map { .success(.sendText($0)) } ?? .failure(.missing("text"))
        case "toast": return str("text").map { .success(.toast($0)) } ?? .failure(.missing("text"))
        case "runPaletteAction": return str("action").map { .success(.runPaletteAction($0)) } ?? .failure(.missing("action"))
        default: return .failure(.unknownCommand(cmd))
        }
    }
}

/// Pure router: authenticates, parses, and hands the command to `execute`.
struct ControlRouter: Sendable {
    var config: ControlConfig
    /// The device name sent in `X-OPad-Host`.
    var host = "opad"
    /// Local `Documents/Sites` directory served loopback-only at `/sites/<project>/`.
    var sitesRoot: URL? = nil

    /// The bearer token matches (never true without a token).
    func bearer(_ req: HTTPRequest) -> Bool {
        guard let token = config.token, !token.isEmpty else { return false }
        return req.headers["authorization"] == "Bearer " + token
    }

    /// Who may use a route: the token from anywhere; without it a loopback or mesh peer, if the route's switch is on.
    func admit(_ req: HTTPRequest, _ access: ControlAccess) -> HTTPResponse? {
        if ControlPeer.isBrowserOrRelayed(req.headers) { return .json(403, ["ok": false, "error": "forbidden"]) }
        if bearer(req) { return nil }
        let open = access == .read ? (config.meshReads || config.meshDrive) : config.meshDrive
        guard open else { return .json(401, ["error": "unauthorized"]) }
        // Judged on the socket peer only; forwarding headers are never read.
        guard ControlPeer.isLoopbackOrMesh(req.peer) else { return .json(403, ["ok": false, "error": "forbidden"]) }
        return nil
    }

    func handle(_ req: HTTPRequest, screenshot: (@Sendable () async -> Data?)? = nil,
                state: (@Sendable () async -> ControlSightState?)? = nil,
                screen: (@Sendable (ControlScreenQuery) async -> ControlSightResult)? = nil,
                bgScreen: (@Sendable (String, ControlScreenQuery) async -> ControlSightResult)? = nil,
                drive: (@Sendable (ControlAction) async -> ControlReply)? = nil,
                execute: @Sendable (ControlCommand) async -> [String: Any]) async -> HTTPResponse {
        if LocalSitesPreview.isSitesRoute(req.path) {
            guard let sitesRoot else { return .json(404, ["ok": false, "error": "sites unavailable"]) }
            return LocalSitesPreview.handle(req, sitesRoot: sitesRoot, authorized: bearer(req))
        }
        guard let route = ControlRoute.find(req.path) else {
            if let refused = admit(req, .drive) { return refused }
            return .json(404, ["error": "not found"])
        }
        // Keyless read access covers only read-scoped methods: anything else needs drive access.
        if let refused = admit(req, route.access(for: req.method)) { return refused }
        guard route.methods.contains(req.method) else { return .json(405, ["error": "method not allowed"]) }
        switch route {
        case .capabilities:
            return .json(200, ControlCapabilities.json)
        case .state:
            guard let snapshot = await state?() else { return .json(503, ["ok": false, "error": "state unavailable"]) }
            return .json(200, snapshot.json)
        case .screen, .screenshot:
            let parsed = route == .screen ? ControlScreenQuery.parse(req.query) : ControlScreenQuery.parseScreenshot(req.query)
            switch parsed {
            case .failure(let bad): return .json(400, ["ok": false, "error": bad.message])
            case .success(let query):
                let inm = req.headers["if-none-match"]
                if let screen { return await screen(query).response(host: host, ifNoneMatch: inm) }
                guard route == .screenshot, let png = await screenshot?() else { return .json(503, ["ok": false, "error": "screen unavailable"]) }
                let etag = ControlSightETag.etag(for: png)
                if ControlSightETag.matches(ifNoneMatch: inm, etag: etag) {
                    return HTTPResponse(status: 304, headers: ["ETag": etag, "Cache-Control": "no-store"], body: Data())
                }
                return HTTPResponse(status: 200, headers: ["Content-Type": "image/png", "Cache-Control": "no-store", "ETag": etag], body: png)
            }
        case .bgScreen:
            var sessionRaw: String? = nil
            var filteredParts: [String] = []
            for part in req.query.split(separator: "&", omittingEmptySubsequences: true) {
                let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                let v = kv.count == 2 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
                if k == "session" { sessionRaw = v } else { filteredParts.append(String(part)) }
            }
            guard let session = AgentSpacePolicy.normalizeSession(sessionRaw) else {
                return .json(400, ["ok": false, "error": "session must match [a-z0-9_-]{1,24}"])
            }
            switch ControlScreenQuery.parse(filteredParts.joined(separator: "&")) {
            case .failure(let bad): return .json(400, ["ok": false, "error": bad.message])
            case .success(let query):
                guard let bgScreen else { return .json(503, ["ok": false, "error": "bg screen unavailable"]) }
                return await bgScreen(session, query).response(host: host, ifNoneMatch: req.headers["if-none-match"])
            }
        case .status: return .json(200, await execute(.status))
        case .command:
            switch ControlCommand.parse(req.body) {
            case .success(let c):
                var out = await execute(c)
                let ok = (out["ok"] as? Bool) ?? true
                out["ok"] = ok
                return .json(ok ? 200 : 422, out)
            case .failure(let e): return .json(400, ["ok": false, "error": "\(e)"])
            }
        default:
            switch ControlAction.parse(route, method: req.method, query: req.query, body: req.body) {
            case .failure(let bad): return .json(400, ["ok": false, "error": bad.message])
            case .success(let action):
                guard let drive else { return .json(503, ["ok": false, "error": "unavailable"]) }
                let reply = await drive(action)
                var body = reply.body
                body["ok"] = reply.status < 300
                return .json(reply.status, body)
            }
        }
    }
}
