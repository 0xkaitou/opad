import Foundation

/// How far a route reaches: `read` looks at the screen, `drive` reads tile content or changes the shell.
enum ControlAccess: Sendable { case read, drive }

/// The control API's routes.
enum ControlRoute: String, CaseIterable, Sendable {
    case state = "/v1/state"
    case screen = "/v1/screen"
    case screenshot = "/v1/screenshot"
    case status = "/v1/status"
    case command = "/v1/command"
    case tileContent = "/v1/tile/content"
    case workspace = "/v1/workspace"
    case tileOpen = "/v1/tile/open"
    case tileFocus = "/v1/tile/focus"
    case tileClose = "/v1/tile/close"
    case tileLayout = "/v1/tile/layout"
    case web = "/v1/web"
    case configReload = "/v1/config/reload"
    case toast = "/v1/toast"
    case barWidget = "/v1/bar/widget"
    case notify = "/v1/notify"

    static func find(_ path: String) -> ControlRoute? {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        return ControlRoute(rawValue: trimmed)
    }

    var access: ControlAccess {
        switch self {
        case .state, .screen, .screenshot: return .read
        default: return .drive
        }
    }

    var methods: Set<String> {
        switch self {
        case .state, .screen, .status, .tileContent: return ["GET"]
        case .screenshot: return ["GET", "HEAD"]
        default: return ["POST"]
        }
    }
}

/// What a drive route answers: an HTTP status and a JSON body (`ok` is set from the status).
struct ControlReply: @unchecked Sendable {
    var status: Int
    var body: [String: Any]
    static func ok(_ body: [String: Any] = [:]) -> ControlReply { ControlReply(status: 200, body: body) }
    static func fail(_ status: Int, _ error: String) -> ControlReply { ControlReply(status: status, body: ["error": error]) }
}

/// One drive request, parsed and checked.
enum ControlAction: Equatable, Sendable {
    enum OpenKind: String, Sendable { case browser, webapp, terminal, files, notes, calculator, viewer }
    struct Open: Equatable, Sendable {
        var kind: OpenKind
        var url: String?
        var isPrivate = false
        var name: String?
        var host: String?
        var path: String?
        var workspace: Int?
    }
    enum WebVerb: String, Sendable { case navigate, back, forward, reload, click, fill, read }
    struct Web: Equatable, Sendable {
        var id: String?
        var verb: WebVerb
        var url: String?
        var selector: String?
        var text: String?
        var value: String?
    }

    case tileContent(id: String?)
    case workspace(Int)
    case open(Open)
    case focus(id: String)
    case close(id: String?)
    case layout(id: String?, floating: Bool?, toggle: Bool)
    case web(Web)
    case configReload
    case toast(String, duration: Double?)
    case barWidget(BarWidgetRequest)
    case notify(NotifyRequest)

    struct Bad: Error, Equatable { var message: String }

    static func parse(_ route: ControlRoute, query: String, body: Data) -> Result<ControlAction, Bad> {
        if route == .tileContent {
            return .success(.tileContent(id: queryValue(query, "id")))
        }
        let object: [String: Any]
        if body.isEmpty || body.allSatisfy({ $0 == 0x20 || $0 == 0x0a || $0 == 0x0d || $0 == 0x09 }) {
            object = [:]
        } else {
            guard let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return .failure(Bad(message: "body must be a JSON object")) }
            object = o
        }
        func str(_ k: String) -> String? {
            guard let s = object[k] as? String else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        func int(_ k: String) -> Int? {
            if let n = object[k] as? Int { return n }
            if let s = object[k] as? String { return Int(s) }
            return nil
        }
        func bool(_ k: String) -> Bool? { object[k] as? Bool }

        switch route {
        case .workspace:
            guard let n = int("workspace") ?? int("index") else { return .failure(Bad(message: "workspace is required")) }
            guard (1...9).contains(n) else { return .failure(Bad(message: "workspace must be 1 to 9")) }
            return .success(.workspace(n))
        case .tileOpen:
            guard let raw = str("kind")?.lowercased() else { return .failure(Bad(message: "kind is required")) }
            let kinds: [String: OpenKind] = ["browser": .browser, "web": .browser, "webapp": .webapp, "terminal": .terminal,
                                             "files": .files, "notes": .notes, "calc": .calculator, "calculator": .calculator,
                                             "viewer": .viewer]
            guard let kind = kinds[raw] else { return .failure(Bad(message: "kind must be browser, webapp, terminal, files, notes, calc or viewer")) }
            var open = Open(kind: kind, url: str("url"), isPrivate: bool("private") ?? false, name: str("name"),
                            host: str("host"), path: str("path"), workspace: int("workspace"))
            if let w = open.workspace, !(1...9).contains(w) { return .failure(Bad(message: "workspace must be 1 to 9")) }
            if let url = open.url {
                guard let checked = webURL(url) else { return .failure(Bad(message: "url must be http or https")) }
                open.url = checked
            }
            if kind == .webapp && open.name == nil && open.url == nil { return .failure(Bad(message: "name or url is required")) }
            if kind == .viewer && open.path == nil { return .failure(Bad(message: "path is required")) }
            return .success(.open(open))
        case .tileFocus:
            guard let id = str("id") else { return .failure(Bad(message: "id is required")) }
            return .success(.focus(id: id))
        case .tileClose:
            return .success(.close(id: str("id")))
        case .tileLayout:
            let floating = bool("floating")
            let toggle = bool("toggleFloat") ?? bool("toggle") ?? false
            guard floating != nil || toggle else { return .failure(Bad(message: "floating or toggleFloat is required")) }
            return .success(.layout(id: str("id"), floating: floating, toggle: toggle))
        case .web:
            guard let raw = str("action")?.lowercased() else { return .failure(Bad(message: "action is required")) }
            guard let verb = WebVerb(rawValue: raw) else { return .failure(Bad(message: "action must be navigate, back, forward, reload, click, fill or read")) }
            var web = Web(id: str("id"), verb: verb, url: str("url"), selector: str("selector"),
                          text: object["text"] as? String, value: object["value"] as? String)
            switch verb {
            case .navigate:
                guard let url = web.url else { return .failure(Bad(message: "url is required")) }
                guard let checked = webURL(url) else { return .failure(Bad(message: "url must be http or https")) }
                web.url = checked
            case .click:
                let text = web.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard web.selector != nil || !text.isEmpty else { return .failure(Bad(message: "selector or text is required")) }
            case .fill:
                guard web.selector != nil else { return .failure(Bad(message: "selector is required")) }
                guard web.value != nil || web.text != nil else { return .failure(Bad(message: "value is required")) }
            case .back, .forward, .reload, .read: break
            }
            return .success(.web(web))
        case .configReload:
            return .success(.configReload)
        case .toast:
            guard let text = str("text") else { return .failure(Bad(message: "text is required")) }
            var duration: Double?
            if let d = object["duration"] as? Double { duration = d } else if let d = object["duration"] as? Int { duration = Double(d) }
            if let d = duration, !(d > 0 && d <= 60) { return .failure(Bad(message: "duration must be over 0 and at most 60 seconds")) }
            return .success(.toast(String(text.prefix(200)), duration: duration))
        case .barWidget:
            return BarWidgetRequest.parse(object).map { .barWidget($0) }
        case .notify:
            return NotifyRequest.parse(object).map { .notify($0) }
        case .state, .screen, .screenshot, .status, .command, .tileContent:
            return .failure(Bad(message: "not an action"))
        }
    }

    /// An http(s) address with a host, else nil. A bare host gets https.
    static func webURL(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = text.contains("://") ? text : "https://" + text
        guard let u = URL(string: candidate), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host?.isEmpty == false else { return nil }
        return candidate
    }

    static func queryValue(_ query: String, _ name: String) -> String? {
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard (parts[0].removingPercentEncoding ?? String(parts[0])) == name, parts.count > 1 else { continue }
            let raw = String(parts[1]).replacingOccurrences(of: "+", with: " ")
            let value = (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }
}

extension ControlScreenQuery {
    /// `GET /v1/screenshot`: the same options as `/v1/screen`, but a full-size PNG unless asked otherwise.
    static func parseScreenshot(_ query: String) -> Result<ControlScreenQuery, BadParameter> {
        parse(query).map { parsed in
            var out = parsed
            let keys = Set(query.split(separator: "&").map { String($0.split(separator: "=", maxSplits: 1).first ?? "") })
            if !keys.contains("format") { out.format = .png }
            if !keys.contains("max_width") { out.maxWidth = 0 }
            return out
        }
    }
}

/// Text sent back from a tile: capped so one page can't flood the reply.
enum ControlText {
    static let maxBytes = 64 * 1024

    /// The text cut to at most `maxBytes` UTF-8 bytes on a character boundary, and whether it was cut.
    static func capped(_ text: String, maxBytes: Int = maxBytes) -> (text: String, truncated: Bool) {
        guard text.utf8.count > maxBytes else { return (text, false) }
        var out = ""
        var used = 0
        for ch in text {
            let n = String(ch).utf8.count
            if used + n > maxBytes { break }
            out.append(ch); used += n
        }
        return (out, true)
    }
}

/// A path given to the API for a Files or Viewer tile, inside the app's Documents folder.
enum ControlFilesPath {
    /// `~`, `~/a/b`, `a/b` (under Documents) or an absolute path under Documents; nil for anything outside it.
    static func resolve(_ raw: String, documents: String) -> String? {
        let docs = FilePath.normalized(documents)
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text == "~" { return docs }
        if text.hasPrefix("~/") { text = String(text.dropFirst(2)) }
        let joined = text.hasPrefix("/") ? text : docs + "/" + text
        var parts: [String] = []
        for part in joined.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        let path = "/" + parts.joined(separator: "/")
        return path == docs || path.hasPrefix(docs + "/") ? path : nil
    }
}

/// The page scripts `POST /v1/web` runs. Every value goes in as a JSON literal, never spliced into code; each script
/// returns a JSON string. None reads a form field's value, a cookie or storage.
enum ControlWebScript {
    static func literal(_ value: String?) -> String {
        guard let value else { return "null" }
        guard let data = try? JSONSerialization.data(withJSONObject: [value]), let text = String(data: data, encoding: .utf8) else { return "null" }
        return String(text.dropFirst().dropLast())
    }

    private static let find = """
    function __opadFind(sel, text) {
      var el = null;
      if (sel) { try { el = document.querySelector(sel); } catch (e) { el = null; } }
      if (el || !text) return el;
      var want = String(text).trim().toLowerCase();
      if (!want) return null;
      var list = document.querySelectorAll('a,button,input[type=submit],input[type=button],input[type=reset],[role=button],[role=link],[role=tab],[role=menuitem],summary,label,[onclick]');
      function label(c) { return String(c.innerText || c.value || c.getAttribute('aria-label') || c.getAttribute('title') || '').trim().toLowerCase(); }
      function shown(c) { var r = c.getBoundingClientRect(); return r.width > 0 && r.height > 0; }
      for (var i = 0; i < list.length; i++) { if (shown(list[i]) && label(list[i]) === want) return list[i]; }
      for (var j = 0; j < list.length; j++) { if (shown(list[j]) && label(list[j]).indexOf(want) >= 0) return list[j]; }
      return null;
    }
    """

    /// Clicks the element `selector` names, or else the first shown control whose text is `text` (then contains it).
    static func click(selector: String?, text: String?) -> String {
        """
        (function(){ \(find)
          var el = __opadFind(\(literal(selector)), \(literal(text ?? selector)));
          if (!el) return JSON.stringify({ok:false, error:'no element matches'});
          try { el.scrollIntoView({block:'center', inline:'center'}); } catch (e) {}
          if (el.focus) el.focus();
          el.click();
          return JSON.stringify({ok:true, tag:el.tagName.toLowerCase()});
        })()
        """
    }

    /// Sets a field's value the way typing would (the native setter, so frameworks see it) and fires input and change.
    static func fill(selector: String, value: String) -> String {
        """
        (function(){ \(find)
          var el = __opadFind(\(literal(selector)), null);
          if (!el) return JSON.stringify({ok:false, error:'no element matches'});
          var v = \(literal(value));
          if (el.focus) el.focus();
          if (el.isContentEditable) { el.textContent = v; }
          else {
            var proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype
              : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype
              : el instanceof HTMLInputElement ? HTMLInputElement.prototype : null;
            if (!proto) return JSON.stringify({ok:false, error:'not a field'});
            var d = Object.getOwnPropertyDescriptor(proto, 'value');
            if (d && d.set) d.set.call(el, v); else el.value = v;
          }
          el.dispatchEvent(new Event('input', {bubbles:true}));
          el.dispatchEvent(new Event('change', {bubbles:true}));
          return JSON.stringify({ok:true, tag:el.tagName.toLowerCase()});
        })()
        """
    }

    /// The page's visible text and title.
    static let read = """
    (function(){ return JSON.stringify({title: document.title || '', text: document.body ? document.body.innerText : ''}); })()
    """

    /// The result object of one of these scripts, or nil.
    static func decode(_ value: Any?) -> [String: Any]? {
        guard let text = value as? String, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// `GET /v1/state` additions: the config's hosts and apps without a single secret, and the bar and dock.
enum ControlStateConfig {
    /// Only these keys of a host leave the device: no key, password, host key, command or proxy.
    static func hosts(_ hosts: [Host]) -> [[String: Any]] {
        hosts.map { h in
            ["name": h.name, "hostname": h.hostname, "port": h.port ?? 22, "username": h.username, "viaTailscale": h.usesTailscale]
        }
    }
    static func webApps(_ apps: [WebPreset]) -> [[String: Any]] {
        apps.map { a in
            var o: [String: Any] = ["name": a.name, "url": a.url]
            o["icon"] = a.icon ?? NSNull()
            return o
        }
    }
    /// Names and target host only: a command line can carry an inline secret.
    static func tuiApps(_ apps: [TUIAppEntry]) -> [[String: Any]] {
        apps.map { a in ["name": a.name, "host": a.host ?? NSNull()] as [String: Any] }
    }
    static func guiApps(_ apps: [GuiAppPreset]) -> [[String: Any]] {
        apps.map { a in ["name": a.name, "host": a.host ?? NSNull(), "backend": a.backend.map { "\($0)" } ?? NSNull()] as [String: Any] }
    }
    static func bar(visible: Bool, position: String, background: String) -> [String: Any] {
        ["visible": visible, "position": position, "background": background]
    }
    static func dock(position: String, visibility: String) -> [String: Any] {
        ["position": position, "visibility": visibility]
    }
}
