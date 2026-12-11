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
    var httpVersion: String = "HTTP/1.1"
    var wantsKeepAlive: Bool {
        let tokens = (headers["connection"] ?? "")
            .lowercased()
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if httpVersion == "HTTP/1.0" {
            return tokens.contains("keep-alive")
        }
        return !tokens.contains("close")
    }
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
        let bodyStart = end.upperBound
        if let te = headers["transfer-encoding"]?.lowercased(), te.contains("chunked") {
            switch decodeChunked(buffer, from: bodyStart) {
            case .need: return .need
            case .invalid: return .invalid
            case let .done(body, nextIndex):
                let ver = first.count >= 3 ? first[2].uppercased() : "HTTP/1.1"
                return .request(HTTPRequest(method: first[0].uppercased(), target: first[1], headers: headers, body: body, httpVersion: ver), consumed: nextIndex - buffer.startIndex)
            }
        }
        let length = headers["content-length"].flatMap { Int($0) } ?? 0
        guard length >= 0, length <= maxBody else { return .invalid }
        guard buffer.endIndex - bodyStart >= length else { return .need }
        let body = buffer.subdata(in: bodyStart..<(bodyStart + length))
        let ver = first.count >= 3 ? first[2].uppercased() : "HTTP/1.1"
        return .request(HTTPRequest(method: first[0].uppercased(), target: first[1], headers: headers, body: body, httpVersion: ver), consumed: (bodyStart + length) - buffer.startIndex)
    }

    private enum ChunkParse { case need, invalid, done(Data, Int) }

    /// RFC 9112 chunked transfer decoding (used by macOS mount_webdav on PUT requests).
    private static func decodeChunked(_ buffer: Data, from start: Int) -> ChunkParse {
        let crlf = Data("\r\n".utf8)
        var cursor = start
        var out = Data()
        while true {
            guard let lineEnd = buffer.range(of: crlf, in: cursor..<buffer.endIndex) else { return .need }
            guard let sizeLine = String(data: buffer[cursor..<lineEnd.lowerBound], encoding: .utf8) else { return .invalid }
            let hexPart = sizeLine.split(separator: ";", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !hexPart.isEmpty, let chunkSize = Int(hexPart, radix: 16), chunkSize >= 0 else { return .invalid }
            cursor = lineEnd.upperBound
            if chunkSize == 0 {
                // Consume optional trailer lines until empty line (CRLF).
                while true {
                    guard let trailerEnd = buffer.range(of: crlf, in: cursor..<buffer.endIndex) else { return .need }
                    if trailerEnd.lowerBound == cursor {
                        return .done(out, trailerEnd.upperBound)
                    }
                    cursor = trailerEnd.upperBound
                }
            }
            guard out.count + chunkSize <= maxBody else { return .invalid }
            guard buffer.endIndex - cursor >= chunkSize + 2 else { return .need }
            out.append(buffer[cursor..<(cursor + chunkSize)])
            let afterChunk = cursor + chunkSize
            guard buffer[afterChunk] == 0x0d, buffer[afterChunk + 1] == 0x0a else { return .invalid }
            cursor = afterChunk + 2
        }
    }

    /// True once complete headers have arrived carrying `Expect: 100-continue`.
    static func expectsContinue(_ buffer: Data) -> Bool {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: buffer[..<end.lowerBound], encoding: .utf8) else { return false }
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if name == "expect" {
                return line[line.index(after: colon)...].lowercased().contains("100-continue")
            }
        }
        return false
    }
}

struct HTTPResponse: Equatable, Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()
    static let reasons = [200: "OK", 201: "Created", 204: "No Content", 206: "Partial Content", 207: "Multi-Status", 304: "Not Modified",
                          400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict",
                          412: "Precondition Failed", 416: "Range Not Satisfiable", 422: "Unprocessable Entity", 423: "Locked",
                          500: "Internal Server Error", 503: "Service Unavailable", 504: "Gateway Timeout", 507: "Insufficient Storage"]
    func serialized(head: Bool = false, keepAlive: Bool = false) -> Data {
        var h = headers
        let noBody = head || status == 204 || status == 304
        if status != 304 {
            h["Content-Length"] = String(body.count)
        }
        h["Connection"] = keepAlive ? "keep-alive" : "close"
        if keepAlive {
            h["Keep-Alive"] = "timeout=30"
        }
        var out = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\n"
        for (k, v) in h.sorted(by: { $0.key < $1.key }) { out += "\(k): \(v)\r\n" }
        out += "\r\n"
        var data = Data(out.utf8)
        if !noBody { data.append(body) }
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
            let user = String(text[..<colon])
            let pass = String(text[text.index(after: colon)...])
            return pass == token || user == token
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
            return HTTPResponse(status: 200, headers: [
                "DAV": "1, 2",
                "MS-Author-Via": "DAV",
                "Allow": "OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY, PROPFIND, PROPPATCH, LOCK, UNLOCK"
            ])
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
        case "PROPPATCH":
            guard exists else { return .json(404, ["error": "not found"]) }
            return proppatch(href: path)
        case "LOCK":
            return lock(request, target: target, exists: exists, isDir: isDir.boolValue, href: path)
        case "UNLOCK":
            return HTTPResponse(status: 204)
        case "MOVE", "COPY":
            guard exists else { return .json(404, ["error": "not found"]) }
            return moveOrCopy(request, source: target, isMove: request.method == "MOVE")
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
        let httpDate = DateFormatter()
        httpDate.locale = Locale(identifier: "en_US_POSIX")
        httpDate.timeZone = TimeZone(identifier: "GMT")
        httpDate.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let isoDate = ISO8601DateFormatter()
        isoDate.formatOptions = [.withInternetDateTime]

        func entry(_ href: String, _ isDir: Bool, _ size: Int, _ date: Date) -> String {
            let escaped = href.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "/").union(.urlPathAllowed)) ?? href
            let name = href.split(separator: "/").last.map(String.init) ?? "/"
            let ext = (name as NSString).pathExtension
            let etag = "\"\(Int(date.timeIntervalSince1970))-\(size)\""
            let fileProps = isDir
                ? "<D:resourcetype><D:collection/></D:resourcetype>"
                : "<D:resourcetype/><D:getcontentlength>\(size)</D:getcontentlength><D:getcontenttype>\(Self.xml(Self.mime(ext)))</D:getcontenttype>"
            return "<D:response><D:href>\(escaped)</D:href><D:propstat><D:prop>"
                + "<D:displayname>\(Self.xml(name))</D:displayname>"
                + fileProps
                + "<D:creationdate>\(isoDate.string(from: date))</D:creationdate>"
                + "<D:getlastmodified>\(httpDate.string(from: date))</D:getlastmodified>"
                + "<D:getetag>\(etag)</D:getetag>"
                + "</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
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

    private func proppatch(href: String) -> HTTPResponse {
        let escaped = href.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "/").union(.urlPathAllowed)) ?? href
        let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">"
            + "<D:response><D:href>\(escaped)</D:href><D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
            + "</D:multistatus>"
        return HTTPResponse(status: 207, headers: ["Content-Type": "application/xml; charset=utf-8"], body: Data(xml.utf8))
    }

    private func lock(_ request: HTTPRequest, target: (root: URL, url: URL, parts: [String]), exists: Bool, isDir: Bool, href: String) -> HTTPResponse {
        var created = false
        if !exists {
            let parent = target.url.deletingLastPathComponent()
            var pd: ObjCBool = false
            guard fm.fileExists(atPath: parent.path, isDirectory: &pd), pd.boolValue else {
                return .json(409, ["error": "parent folder missing"])
            }
            guard (try? Data().write(to: target.url, options: .atomic)) != nil else {
                return .json(507, ["error": "create failed"])
            }
            created = true
        }
        let token = "opaquelocktoken:" + UUID().uuidString.lowercased()
        let depth = request.headers["depth"] ?? "0"
        let escaped = href.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "/").union(.urlPathAllowed)) ?? href
        let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:prop xmlns:D=\"DAV:\"><D:lockdiscovery><D:activelock>"
            + "<D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope>"
            + "<D:depth>\(Self.xml(depth))</D:depth><D:timeout>Second-600</D:timeout>"
            + "<D:locktoken><D:href>\(token)</D:href></D:locktoken>"
            + "<D:lockroot><D:href>\(escaped)</D:href></D:lockroot>"
            + "</D:activelock></D:lockdiscovery></D:prop>"
        return HTTPResponse(
            status: created ? 201 : 200,
            headers: ["Content-Type": "application/xml; charset=utf-8", "Lock-Token": "<\(token)>"],
            body: Data(xml.utf8)
        )
    }

    private func moveOrCopy(_ request: HTTPRequest, source: (root: URL, url: URL, parts: [String]), isMove: Bool) -> HTTPResponse {
        if isMove && source.parts.count <= 1 { return .json(403, ["error": "cannot move a root"]) }
        guard let rawDest = request.headers["destination"]?.trimmingCharacters(in: .whitespaces), !rawDest.isEmpty else {
            return .json(400, ["error": "Destination header required"])
        }
        let destPath: String
        if let u = URL(string: rawDest), u.scheme != nil {
            destPath = u.path
        } else {
            destPath = rawDest.removingPercentEncoding ?? rawDest
        }
        guard let dest = resolve(destPath), dest.parts.count > 1 else {
            return .json(403, ["error": "invalid destination"])
        }
        let parent = dest.url.deletingLastPathComponent()
        var pd: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &pd), pd.boolValue else {
            return .json(409, ["error": "destination parent missing"])
        }
        let destExists = fm.fileExists(atPath: dest.url.path)
        let overwrite = (request.headers["overwrite"]?.uppercased() ?? "T") != "F"
        if destExists && !overwrite {
            return HTTPResponse(status: 412)
        }
        do {
            if destExists { try fm.removeItem(at: dest.url) }
            if isMove {
                try fm.moveItem(at: source.url, to: dest.url)
            } else {
                try fm.copyItem(at: source.url, to: dest.url)
            }
            return HTTPResponse(status: destExists ? 204 : 201)
        } catch {
            return .json(500, ["error": isMove ? "move failed" : "copy failed"])
        }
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


/// Pure mount URL & token helper for OPad's built-in HTTP/WebDAV server (:8490).
/// Generates native OS mount commands (macOS Finder, Linux Dolphin/Nautilus/Folio, Windows Explorer)
/// without any third-party apps or cloud relay.
enum FileServerMountInfo {
    static let panelName = "setup-webdav-mount"
    static let defaultPort: UInt16 = 8490
    static let defaultRoot = "Documents"

    struct MountGuide: Equatable, Sendable {
        let host: String
        let port: UInt16
        let rootName: String

        var httpURL: String { "http://\(host):\(port)/\(rootName)" }
        var davURL: String { "dav://\(host):\(port)/\(rootName)" }
        var macOSCommand: String { "⌘K → \(httpURL)" }
        var linuxCommand: String { davURL }
        var windowsCommand: String { "Map Network Drive → \(httpURL)" }
    }

    static func mountGuide(
        ip: String?,
        port: UInt16 = defaultPort,
        rootName: String = defaultRoot
    ) -> MountGuide {
        let cleanHost = ip?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedHost = cleanHost.isEmpty ? "<ipad-ip>" : cleanHost
        let cleanRoot = rootName.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.whitespacesAndNewlines))
        let resolvedRoot = cleanRoot.isEmpty ? defaultRoot : cleanRoot
        return MountGuide(host: resolvedHost, port: port, rootName: resolvedRoot)
    }

    /// Generates a URL-safe alphanumeric local WebDAV token (never logged).
    static func generateToken(length: Int = 24) -> String {
        let alphabet = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var rng = SystemRandomNumberGenerator()
        let count = max(12, length)
        return String((0..<count).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] })
    }
}
