import Foundation

/// Pure loopback-only static site preview router serving `Documents/Sites/<project>/` at
/// `http://127.0.0.1:<port>/sites/<project>/` so Codex / On-Device Linux can live-preview
/// HTML/CSS/JS prototypes inside a tiled OPad Browser (`WKWebView`) with zero custom headers.
enum LocalSitesPreview {
    static let routePrefix = "/sites"

    static func isSitesRoute(_ path: String) -> Bool {
        path == routePrefix || path.hasPrefix(routePrefix + "/")
    }

    static func handle(_ req: HTTPRequest, sitesRoot: URL, authorized: Bool = false) -> HTTPResponse {
        guard req.method == "GET" || req.method == "HEAD" else {
            return .json(405, ["ok": false, "error": "method not allowed"])
        }

        // Refuse proxy/funnel relays even if peer looks local.
        if isRelayed(req.headers) {
            return .json(403, ["ok": false, "error": "forbidden"])
        }

        // Unauthenticated browser loading is strictly loopback-only (`127.0.0.1` / `::1`);
        // remote LAN / Tailscale peers require a valid Bearer token (`authorized == true`).
        guard ControlPeer.isLoopback(req.peer) || authorized else {
            return .json(403, ["ok": false, "error": "loopback only"])
        }

        let rawPath = req.path
        if rawPath.contains("\0") || rawPath.contains("\\") {
            return .json(403, ["ok": false, "error": "invalid path"])
        }
        // Reject encoded traversal or encoded path separators before decoding too.
        let lowerRaw = rawPath.lowercased()
        if lowerRaw.contains("%2e") || lowerRaw.contains("%2f") || lowerRaw.contains("%5c") || lowerRaw.contains("%00") {
            return .json(403, ["ok": false, "error": "path traversal refused"])
        }

        let suffixRaw: String
        if rawPath == routePrefix {
            suffixRaw = ""
        } else {
            suffixRaw = String(rawPath.dropFirst(routePrefix.count + 1))
        }

        let rawSegments = suffixRaw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var decodedSegments: [String] = []
        decodedSegments.reserveCapacity(rawSegments.count)
        for seg in rawSegments {
            guard let decoded = seg.removingPercentEncoding else {
                return .json(403, ["ok": false, "error": "invalid encoding"])
            }
            if decoded.isEmpty || decoded == "." || decoded == ".." || decoded.hasPrefix(".") || decoded.contains("/") || decoded.contains("\\") || decoded.contains("\0") {
                return .json(403, ["ok": false, "error": "forbidden path"])
            }
            decodedSegments.append(decoded)
        }

        let fm = FileManager.default
        let rootCanonical = sitesRoot.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootCanonical.path.hasSuffix("/") ? rootCanonical.path : rootCanonical.path + "/"

        // Root `/sites` -> 301 `/sites/`
        if decodedSegments.isEmpty && !rawPath.hasSuffix("/") {
            return HTTPResponse(
                status: 301,
                headers: ["Location": "\(routePrefix)/", "Cache-Control": "no-store"],
                body: Data()
            )
        }

        var candidate = rootCanonical
        for seg in decodedSegments {
            candidate.appendPathComponent(seg)
        }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        if resolved.path != rootCanonical.path && !resolved.path.hasPrefix(rootPrefix) {
            return .json(403, ["ok": false, "error": "path escapes sites root"])
        }

        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: resolved.path, isDirectory: &isDir)

        if !exists {
            if decodedSegments.isEmpty {
                return directoryListingResponse(in: nil)
            }
            return .json(404, ["ok": false, "error": "not found"])
        }

        if isDir.boolValue {
            if !rawPath.hasSuffix("/") {
                return HTTPResponse(
                    status: 301,
                    headers: ["Location": "\(rawPath)/", "Cache-Control": "no-store"],
                    body: Data()
                )
            }
            let indexURL = resolved.appendingPathComponent("index.html").resolvingSymlinksInPath().standardizedFileURL
            var idxIsDir: ObjCBool = false
            if indexURL.path.hasPrefix(rootPrefix),
               fm.fileExists(atPath: indexURL.path, isDirectory: &idxIsDir),
               !idxIsDir.boolValue {
                return serveFile(indexURL)
            }
            if decodedSegments.isEmpty {
                return directoryListingResponse(in: resolved)
            }
            return .json(404, ["ok": false, "error": "index.html not found"])
        }

        return serveFile(resolved)
    }

    static func mimeType(for filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs", "cjs": return "application/javascript; charset=utf-8"
        case "json", "map": return "application/json"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf", "otf": return "font/ttf"
        case "txt", "md", "xml", "csv": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    private static func isRelayed(_ headers: [String: String]) -> Bool {
        headers.keys.contains { name in
            let n = name.trimmingCharacters(in: .whitespaces).lowercased()
            return n == "tailscale-funnel-request" || n == "x-forwarded-for" || n == "forwarded"
        }
    }

    private static func serveFile(_ url: URL) -> HTTPResponse {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return .json(500, ["ok": false, "error": "cannot read file"])
        }
        return HTTPResponse(
            status: 200,
            headers: [
                "Content-Type": mimeType(for: url.lastPathComponent),
                "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff"
            ],
            body: data
        )
    }

    private static func directoryListingResponse(in root: URL?) -> HTTPResponse {
        var folders: [String] = []
        if let root {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for entry in entries {
                let name = entry.lastPathComponent
                guard !name.hasPrefix(".") else { continue }
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    folders.append(name)
                }
            }
            folders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        let itemsHTML: String
        if folders.isEmpty {
            itemsHTML = "<p class=\"empty\">No sites yet. Create <code>~/ipad/Sites/&lt;name&gt;/index.html</code>.</p>"
        } else {
            let links = folders.map { name -> String in
                let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
                let escaped = escapeHTML(name)
                return "<li><a href=\"./\(encoded)/\">\(escaped)/</a></li>"
            }.joined(separator: "\n")
            itemsHTML = "<ul>\n\(links)\n</ul>"
        }

        let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>OPad Local Sites</title>
        <style>
        body{margin:0;padding:32px;background:#1a1b26;color:#c0caf5;font:15px/1.6 ui-monospace,SFMono-Regular,Menlo,monospace}
        h1{margin:0 0 16px;font-size:18px;color:#7aa2f7;letter-spacing:.04em}
        ul{list-style:none;padding:0;margin:0;border-top:1px solid #292e42}
        li{border-bottom:1px solid #292e42}
        a{display:block;padding:10px 4px;color:#7dcfff;text-decoration:none}
        a:hover{color:#c0caf5}
        .empty{color:#787c99}
        code{color:#9ece6a}
        </style>
        </head>
        <body>
        <h1>OPad · /sites/</h1>
        \(itemsHTML)
        </body>
        </html>
        """
        return HTTPResponse(
            status: 200,
            headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff"
            ],
            body: Data(html.utf8)
        )
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
