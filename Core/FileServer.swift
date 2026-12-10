import Foundation

/// `fileServer` block of `omarchy-pad.json`: an opt-in HTTP + WebDAV server over OPad's Documents folder
/// (and any user-picked folders). A bearer token is mandatory; without one the server never starts.
struct FileServerConfig: Codable, Equatable, Sendable {
    var enabled: Bool?
    var port: Int?
    var token: String?
    /// Optional local address to bind to (e.g. the Tailscale address). Default: all interfaces.
    var bindAddress: String?
    var listenPort: UInt16 { UInt16(clamping: min(max(port ?? 8490, 1024), 65535)) }
    var isEnabled: Bool { enabled == true && !(token ?? "").isEmpty }
}

struct HTTPRequest: Equatable, Sendable {
    var method: String
    var target: String
    var headers: [String: String]   // lowercased names
    var body: Data
    /// The socket peer's IP address, set by the listener from the connection (never from a header). Nil in tests
    /// that build a request by hand, and for any peer the listener cannot name.
    var peer: String? = nil
    var path: String {
        let raw = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        return raw.removingPercentEncoding ?? raw
    }
    var query: String { target.contains("?") ? String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[1]) : "" }

    /// Parses a complete request from `buffer`; nil while more bytes are needed. `.failure` for malformed/oversize.
    enum Parse { case need, request(HTTPRequest, consumed: Int), invalid }
    static let maxBody = 256 * 1024 * 1024
    static func parse(_ buffer: Data) -> Parse {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return buffer.count > 64 * 1024 ? .invalid : .need }
        guard let head = String(data: buffer[..<end.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard first.count >= 2 else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = headers["content-length"].flatMap { Int($0) } ?? 0
        guard length >= 0, length <= maxBody else { return .invalid }
        let bodyStart = end.upperBound
        guard buffer.count - bodyStart >= length else { return .need }
        let body = buffer.subdata(in: bodyStart..<(bodyStart + length))
        return .request(HTTPRequest(method: first[0].uppercased(), target: first[1], headers: headers, body: body), consumed: bodyStart + length)
    }
}

struct HTTPResponse: Equatable, Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()
    static let reasons = [200: "OK", 201: "Created", 204: "No Content", 206: "Partial Content", 207: "Multi-Status", 400: "Bad Request",
                          401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict",
                          416: "Range Not Satisfiable", 423: "Locked", 500: "Internal Server Error", 503: "Service Unavailable", 507: "Insufficient Storage"]
    func serialized(head: Bool = false) -> Data {
        var h = headers
        h["Content-Length"] = String(body.count)
        h["Connection"] = "close"
        var out = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\n"
        for (k, v) in h.sorted(by: { $0.key < $1.key }) { out += "\(k): \(v)\r\n" }
        out += "\r\n"
        var data = Data(out.utf8)
        if !head { data.append(body) }
        return data
    }
    static func json(_ status: Int, _ object: Any) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: data)
    }
}

/// Pure request handler over named roots. Every path is resolved inside its root; `..` and symlink escapes are refused.
struct FileServerRouter {
    var roots: [(name: String, url: URL)]
    var token: String
    var fm = FileManager.default
    /// Called after a PUT has written a file, with the path's parts (root name first) and the body written.
    var onWrite: (@Sendable (_ parts: [String], _ body: Data) -> Void)?

    func authorized(_ request: HTTPRequest) -> Bool {
        guard !token.isEmpty, let value = request.headers["authorization"] else { return false }
        if value == "Bearer " + token { return true }
        if value.hasPrefix("Basic "), let raw = Data(base64Encoded: String(value.dropFirst(6))),
           let text = String(data: raw, encoding: .utf8), let colon = text.firstIndex(of: ":") {
            return String(text[text.index(after: colon)...]) == token
        }
        return false
    }

    /// Maps "/Documents/a/b" to a real URL inside that root.
    func resolve(_ path: String) -> (root: URL, url: URL, parts: [String])? {
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first, let root = roots.first(where: { $0.name == first }) else { return nil }
        let rest = Array(parts.dropFirst())
        guard !rest.contains(where: { $0 == ".." || $0 == "." || $0.contains("\0") }) else { return nil }
        var url = root.url
        for p in rest { url.appendPathComponent(p) }
        let base = root.url.resolvingSymlinksInPath().path
        let real = url.resolvingSymlinksInPath().path
        guard real == base || real.hasPrefix(base + "/") else { return nil }
        return (root.url, url, parts)
    }

    func handle(_ request: HTTPRequest) -> HTTPResponse {
        guard authorized(request) else {
            return HTTPResponse(status: 401, headers: ["WWW-Authenticate": "Basic realm=\"files\"", "Content-Type": "text/plain"], body: Data("unauthorized".utf8))
        }
        let path = request.path
        if request.method == "OPTIONS" {
            return HTTPResponse(status: 200, headers: ["DAV": "1", "Allow": "OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, PROPFIND"])
        }
        if path == "/" || path.isEmpty {
            switch request.method {
            case "GET": return .json(200, ["path": "/", "entries": roots.map { ["name": $0.name, "type": "dir", "size": 0] as [String: Any] }])
            case "HEAD": return HTTPResponse(status: 200)
            case "PROPFIND": return propfind(request, rootListing: true, url: nil, href: "/")
            default: return .json(405, ["error": "roots are read-only"])
            }
        }
        guard let target = resolve(path) else { return .json(404, ["error": "not found"]) }
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: target.url.path, isDirectory: &isDir)
        switch request.method {
        case "GET", "HEAD":
            guard exists else { return .json(404, ["error": "not found"]) }
            if isDir.boolValue { return listing(target.url, path: path) }
            return file(request, target.url)
        case "PUT":
            if exists && isDir.boolValue { return .json(405, ["error": "is a directory"]) }
            let parent = target.url.deletingLastPathComponent()
            // Documents/icons/ is made on the first icon dropped in; any other missing folder is still a conflict.
            if UserIconWrite.applies(parts: target.parts) { try? fm.createDirectory(at: parent, withIntermediateDirectories: true) }
            var pd: ObjCBool = false
            guard fm.fileExists(atPath: parent.path, isDirectory: &pd), pd.boolValue else { return .json(409, ["error": "parent folder missing"]) }
            do { try request.body.write(to: target.url, options: .atomic) } catch { return .json(507, ["error": "write failed"]) }
            onWrite?(target.parts, request.body)
            return HTTPResponse(status: exists ? 204 : 201)
        case "DELETE":
            guard exists else { return .json(404, ["error": "not found"]) }
            guard target.parts.count > 1 else { return .json(403, ["error": "cannot delete a root"]) }
            do { try fm.removeItem(at: target.url) } catch { return .json(500, ["error": "delete failed"]) }
            return HTTPResponse(status: 204)
        case "MKCOL":
            if exists { return .json(405, ["error": "exists"]) }
            do { try fm.createDirectory(at: target.url, withIntermediateDirectories: false) } catch { return .json(409, ["error": "parent folder missing"]) }
            return HTTPResponse(status: 201)
        case "PROPFIND":
            guard exists else { return .json(404, ["error": "not found"]) }
            return propfind(request, rootListing: false, url: target.url, href: path)
        default:
            return .json(405, ["error": "method not allowed"])
        }
    }

    private func attributes(_ url: URL) -> (isDir: Bool, size: Int, modified: Date) {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        return (v?.isDirectory ?? false, v?.fileSize ?? 0, v?.contentModificationDate ?? Date(timeIntervalSince1970: 0))
    }

    private func listing(_ url: URL, path: String) -> HTTPResponse {
        let names = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
        let entries: [[String: Any]] = names.map { name in
            let a = attributes(url.appendingPathComponent(name))
            return ["name": name, "type": a.isDir ? "dir" : "file", "size": a.isDir ? 0 : a.size,
                    "modified": Int(a.modified.timeIntervalSince1970 * 1000)]
        }
        return .json(200, ["path": path, "entries": entries])
    }

    private func file(_ request: HTTPRequest, _ url: URL) -> HTTPResponse {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .json(500, ["error": "read failed"]) }
        var headers = ["Accept-Ranges": "bytes", "Content-Type": Self.mime(url.pathExtension)]
        if let range = request.headers["range"], range.hasPrefix("bytes=") {
            let spec = range.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            var start = 0, end = data.count - 1
            if spec.count == 2 {
                if spec[0].isEmpty, let n = Int(spec[1]) { start = max(0, data.count - n) }
                else if let s = Int(spec[0]) { start = s; if let e = Int(spec[1]) { end = min(e, data.count - 1) } }
                else { return HTTPResponse(status: 416) }
            }
            guard start <= end, start < data.count else { return HTTPResponse(status: 416, headers: ["Content-Range": "bytes */\(data.count)"]) }
            headers["Content-Range"] = "bytes \(start)-\(end)/\(data.count)"
            return HTTPResponse(status: 206, headers: headers, body: data.subdata(in: start..<(end + 1)))
        }
        return HTTPResponse(status: 200, headers: headers, body: data)
    }

    private func propfind(_ request: HTTPRequest, rootListing: Bool, url: URL?, href: String) -> HTTPResponse {
        func entry(_ href: String, _ isDir: Bool, _ size: Int, _ date: Date) -> String {
            let escaped = href.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "/").union(.urlPathAllowed)) ?? href
            let http = DateFormatter(); http.locale = Locale(identifier: "en_US_POSIX"); http.timeZone = TimeZone(identifier: "GMT")
            http.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            return "<D:response><D:href>\(escaped)</D:href><D:propstat><D:prop>"
                + "<D:displayname>\(Self.xml(href.split(separator: "/").last.map(String.init) ?? "/"))</D:displayname>"
                + (isDir ? "<D:resourcetype><D:collection/></D:resourcetype>" : "<D:resourcetype/><D:getcontentlength>\(size)</D:getcontentlength>")
                + "<D:getlastmodified>\(http.string(from: date))</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        }
        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">"
        let depth1 = request.headers["depth"] != "0"
        let base = href.hasSuffix("/") ? href : href + "/"
        if rootListing {
            xml += entry("/", true, 0, Date())
            if depth1 { for r in roots { xml += entry("/" + r.name + "/", true, 0, Date()) } }
        } else if let url {
            let a = attributes(url)
            xml += entry(a.isDir ? base : href, a.isDir, a.size, a.modified)
            if a.isDir, depth1 {
                for name in ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted() {
                    let c = attributes(url.appendingPathComponent(name))
                    xml += entry(base + name + (c.isDir ? "/" : ""), c.isDir, c.size, c.modified)
                }
            }
        }
        xml += "</D:multistatus>"
        return HTTPResponse(status: 207, headers: ["Content-Type": "application/xml; charset=utf-8"], body: Data(xml.utf8))
    }

    static func xml(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
    static func mime(_ ext: String) -> String {
        ["txt": "text/plain; charset=utf-8", "md": "text/markdown; charset=utf-8", "json": "application/json", "html": "text/html; charset=utf-8",
         "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "pdf": "application/pdf",
         "mp4": "video/mp4", "m4a": "audio/mp4", "wav": "audio/wav", "zip": "application/zip"][ext.lowercased()] ?? "application/octet-stream"
    }
}

/// A PUT of the app's own config through the file server is applied at once, without a restart.
enum ConfigHotReload {
    static let parts = ["Documents", "omarchy-pad.json"]

    /// True for a write of Documents/omarchy-pad.json whose body is a JSON object (an empty body is not applied).
    static func applies(parts: [String], body: Data) -> Bool {
        guard parts == Self.parts else { return false }
        return (try? JSONSerialization.jsonObject(with: body)) is [String: Any]
    }
}

/// A PNG written straight into Documents/icons/ (the user's app icons) is picked up at once.
enum UserIconWrite {
    static func applies(parts: [String]) -> Bool {
        parts.count == 3 && parts[0] == "Documents" && parts[1] == "icons" && parts[2].lowercased().hasSuffix(".png")
            && UserAppIcons.sanitized(parts[2]) == parts[2]
    }
}
