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
    case capabilities = "/v1/capabilities"
    case settings = "/v1/settings"
    case themes = "/v1/themes"
    case action = "/v1/action"
    case tileMove = "/v1/tile/move"
    case tileFullscreen = "/v1/tile/fullscreen"
    case tileResize = "/v1/tile/resize"
    case terminalInput = "/v1/terminal/input"
    case batch = "/v1/batch"
    case what = "/v1/what"

    static func find(_ path: String) -> ControlRoute? {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        return ControlRoute(rawValue: trimmed)
    }

    var access: ControlAccess {
        switch self {
        case .state, .screen, .screenshot, .capabilities, .themes, .what: return .read
        default: return .drive
        }
    }

    /// Method-aware access: `GET /v1/settings` is read-only; `POST /v1/settings` and unsupported methods need drive.
    func access(for method: String) -> ControlAccess {
        guard methods.contains(method) else { return .drive }
        if self == .settings { return method == "GET" ? .read : .drive }
        return access
    }

    var methods: Set<String> {
        switch self {
        case .state, .screen, .status, .tileContent, .capabilities, .themes, .what: return ["GET"]
        case .screenshot: return ["GET", "HEAD"]
        case .settings: return ["GET", "POST"]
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
    enum OpenKind: String, CaseIterable, Sendable {
        case browser, webapp, terminal, files, notes, calculator, viewer
        case gameStream, localLinux, sketch, gameVibes, settings
    }
    struct Open: Equatable, Sendable {
        var kind: OpenKind
        var url: String?
        var isPrivate = false
        var name: String?
        var host: String?
        var path: String?
        var workspace: Int?
        var app: String? = nil
        var slug: String? = nil
    }
    enum WebVerb: String, CaseIterable, Sendable { case navigate, back, forward, reload, click, fill, read, scroll, press, elements }
    struct Web: Equatable, Sendable {
        var id: String?
        var verb: WebVerb
        var url: String?
        var selector: String?
        var text: String?
        var value: String?
        var direction: ControlWebScrollDirection? = nil
        var pixels: Int? = nil
        var key: ControlWebPressKey? = nil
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
    case getSettings
    case patchSettings(ControlSettingsPatch)
    case themes
    case shellAction(ControlShellAction)
    case tileMove(id: String?, workspace: Int)
    case tileFullscreen(id: String?, fullscreen: Bool?, toggle: Bool)
    case tileResize(id: String?, delta: Double)
    case terminalInput(ControlTerminalInput)
    case batch(ControlBatchRequest)
    case what

    struct Bad: Error, Equatable { var message: String }

    static func parse(_ route: ControlRoute, method: String = "POST", query: String, body: Data) -> Result<ControlAction, Bad> {
        if route == .tileContent {
            return .success(.tileContent(id: queryValue(query, "id")))
        }
        if route == .themes {
            return .success(.themes)
        }
        if route == .what {
            return .success(.what)
        }
        if route == .settings && method == "GET" {
            return .success(.getSettings)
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
            let kinds: [String: OpenKind] = [
                "browser": .browser, "web": .browser, "webapp": .webapp, "terminal": .terminal,
                "files": .files, "notes": .notes, "calc": .calculator, "calculator": .calculator,
                "viewer": .viewer, "gamestream": .gameStream, "game-stream": .gameStream, "game_stream": .gameStream,
                "locallinux": .localLinux, "local-linux": .localLinux, "local_linux": .localLinux,
                "sketch": .sketch, "pencil": .sketch,
                "gamevibes": .gameVibes, "game-vibes": .gameVibes, "game_vibes": .gameVibes, "game": .gameVibes,
                "settings": .settings
            ]
            guard let kind = kinds[raw] else {
                return .failure(Bad(message: "kind must be browser, webapp, terminal, files, notes, calc, viewer, gameStream, localLinux, sketch, gameVibes or settings"))
            }
            let app = str("app")?.lowercased()
            if kind == .gameStream, let app, !["steam", "heroic", "desktop", "test-pattern"].contains(app) {
                return .failure(Bad(message: "app must be steam, heroic, desktop or test-pattern"))
            }
            var open = Open(kind: kind, url: str("url"), isPrivate: bool("private") ?? false, name: str("name"),
                            host: str("host"), path: str("path"), workspace: int("workspace"),
                            app: app, slug: str("slug") ?? (kind == .gameVibes ? str("name") : nil))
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
        case .tileMove:
            guard let w = int("workspace") else { return .failure(Bad(message: "workspace is required")) }
            guard (1...9).contains(w) else { return .failure(Bad(message: "workspace must be 1 to 9")) }
            return .success(.tileMove(id: str("id"), workspace: w))
        case .tileFullscreen:
            let fullscreen = object["fullscreen"].flatMap(ControlJSONType.strictBool)
            if object["fullscreen"] != nil && fullscreen == nil {
                return .failure(Bad(message: "fullscreen must be a boolean"))
            }
            let toggle: Bool
            if let rawToggle = object["toggle"] {
                guard let b = ControlJSONType.strictBool(rawToggle) else {
                    return .failure(Bad(message: "toggle must be a boolean"))
                }
                toggle = b
            } else {
                toggle = fullscreen == nil
            }
            return .success(.tileFullscreen(id: str("id"), fullscreen: fullscreen, toggle: toggle))
        case .tileResize:
            guard let rawDelta = object["delta"], let delta = ControlJSONType.strictDouble(rawDelta) else {
                return .failure(Bad(message: "delta must be a number"))
            }
            guard delta != 0 else { return .failure(Bad(message: "delta must be non-zero")) }
            return .success(.tileResize(id: str("id"), delta: ControlTileResize.clamp(delta)))
        case .terminalInput:
            return ControlTerminalInput.parse(object).map { .terminalInput($0) }
        case .batch:
            return ControlBatchRequest.parse(object).map { .batch($0) }
        case .settings:
            return ControlSettingsPatch.parse(object).map { .patchSettings($0) }
        case .action:
            guard let raw = str("action") else { return .failure(Bad(message: "action is required")) }
            guard let parsed = ControlShellAction(rawValue: raw) else {
                return .failure(Bad(message: "unknown action: \(raw)"))
            }
            return .success(.shellAction(parsed))
        case .web:
            guard let raw = str("action")?.lowercased() else { return .failure(Bad(message: "action is required")) }
            guard let verb = WebVerb(rawValue: raw) else { return .failure(Bad(message: "action must be navigate, back, forward, reload, click, fill, read, scroll, press or elements")) }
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
            case .scroll:
                guard let rawDir = str("direction")?.lowercased(), let dir = ControlWebScrollDirection(rawValue: rawDir) else {
                    return .failure(Bad(message: "direction must be up, down, top or bottom"))
                }
                if let rawPx = object["pixels"] {
                    guard let px = ControlJSONType.strictInt(rawPx), px > 0, px <= 50_000 else {
                        return .failure(Bad(message: "pixels must be an integer between 1 and 50000"))
                    }
                    web.pixels = px
                } else {
                    web.pixels = 500
                }
                web.direction = dir
            case .press:
                guard let rawKey = str("key"), let key = ControlWebPressKey.parse(rawKey) else {
                    return .failure(Bad(message: "key must be Enter, Escape, Tab, Space, ArrowUp or ArrowDown"))
                }
                web.key = key
            case .back, .forward, .reload, .read, .elements: break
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
        case .state, .screen, .screenshot, .status, .command, .tileContent, .capabilities, .themes, .what:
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

    /// Scrolls the page vertically in the requested direction.
    static func scroll(direction: ControlWebScrollDirection, pixels: Int) -> String {
        let px = max(1, min(50_000, pixels))
        let action: String
        switch direction {
        case .up: action = "window.scrollBy(0, -\(px));"
        case .down: action = "window.scrollBy(0, \(px));"
        case .top: action = "window.scrollTo(0, 0);"
        case .bottom: action = "window.scrollTo(0, Math.max(document.body ? document.body.scrollHeight : 0, document.documentElement ? document.documentElement.scrollHeight : 0));"
        }
        return """
        (function(){
          \(action)
          return JSON.stringify({ok:true, direction:\(literal(direction.rawValue)), scrollY: Math.round(window.scrollY || 0)});
        })()
        """
    }

    /// Dispatches a keyboard key event to the active element (or document body).
    static func press(key: ControlWebPressKey) -> String {
        """
        (function(){
          var target = document.activeElement || document.body || document.documentElement;
          if (!target) return JSON.stringify({ok:false, error:'no active element'});
          var init = {key:\(literal(key.domKey)), code:\(literal(key.domCode)), keyCode:\(key.keyCode), which:\(key.keyCode), bubbles:true, cancelable:true};
          var kd = new KeyboardEvent('keydown', init);
          var notCancelled = target.dispatchEvent(kd);
          if (notCancelled && \(literal(key.rawValue)) === 'Enter') {
            if (target.form && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA')) {
              if (target.form.requestSubmit) { try { target.form.requestSubmit(); } catch (e) {} }
              else { try { target.form.submit(); } catch (e) {} }
            } else if (target.tagName === 'A' || target.tagName === 'BUTTON' || target.getAttribute('role') === 'button') {
              target.click();
            }
          }
          target.dispatchEvent(new KeyboardEvent('keyup', init));
          return JSON.stringify({ok:true, key:\(literal(key.rawValue)), tag:(target.tagName || '').toLowerCase()});
        })()
        """
    }

    /// Up to 60 visible interactive controls for 1-turn clicking/filling without screenshots.
    /// Never reads input[type=password] values, cookies, or web storage.
    static let elements = #"""
    (function(){
      var selector = 'a,button,input,textarea,select,[role="button"],[role="link"],[contenteditable="true"]';
      var nodes = document.querySelectorAll(selector);
      var out = [];
      function esc(s) {
        if (window.CSS && CSS.escape) return CSS.escape(s);
        return String(s).replace(/([^a-zA-Z0-9_-])/g, '\\$1');
      }
      function attrEsc(s) {
        return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"');
      }
      function uniqueSel(el) {
        var tag = (el.tagName || '').toLowerCase();
        if (el.id) {
          var byId = '#' + esc(el.id);
          try { if (document.querySelectorAll(byId).length === 1) return byId; } catch (e) {}
        }
        var name = el.getAttribute && el.getAttribute('name');
        if (name) {
          var byName = tag + '[name="' + attrEsc(name) + '"]';
          try { if (document.querySelectorAll(byName).length === 1) return byName; } catch (e) {}
        }
        var aria = el.getAttribute && el.getAttribute('aria-label');
        if (aria) {
          var byAria = tag + '[aria-label="' + attrEsc(aria) + '"]';
          try { if (document.querySelectorAll(byAria).length === 1) return byAria; } catch (e) {}
        }
        var parts = [];
        var cur = el;
        while (cur && cur.nodeType === 1 && parts.length < 5) {
          var t = cur.tagName.toLowerCase();
          if (cur.id) { parts.unshift('#' + esc(cur.id)); break; }
          var idx = 1;
          var sib = cur.previousElementSibling;
          while (sib) { if (sib.tagName === cur.tagName) idx++; sib = sib.previousElementSibling; }
          parts.unshift(t + ':nth-of-type(' + idx + ')');
          cur = cur.parentElement;
        }
        return parts.join(' > ');
      }
      for (var i = 0; i < nodes.length && out.length < 60; i++) {
        var el = nodes[i];
        var r = el.getBoundingClientRect();
        if (!r || r.width <= 0 || r.height <= 0) continue;
        var st = window.getComputedStyle ? window.getComputedStyle(el) : null;
        if (st && (st.display === 'none' || st.visibility === 'hidden' || st.opacity === '0')) continue;
        var tag = (el.tagName || '').toLowerCase();
        var type = (el.getAttribute('type') || '').toLowerCase();
        if (tag === 'input' && type === 'hidden') continue;
        var role = el.getAttribute('role') || (tag === 'a' ? 'link' : tag === 'button' ? 'button' : (tag === 'input' ? (type || 'text') : tag));
        var text = '';
        if (tag === 'input') {
          if (type === 'password') {
            text = '';
          } else if (type === 'submit' || type === 'button' || type === 'reset') {
            text = String(el.getAttribute('value') || el.getAttribute('aria-label') || '').trim();
          } else {
            text = String(el.getAttribute('aria-label') || el.getAttribute('title') || '').trim();
          }
        } else if (tag === 'textarea' || tag === 'select') {
          text = String(el.getAttribute('aria-label') || el.getAttribute('title') || '').trim();
        } else {
          text = String(el.innerText || el.getAttribute('aria-label') || el.getAttribute('title') || '').replace(/\s+/g, ' ').trim();
        }
        var placeholder = String(el.getAttribute('placeholder') || '').trim();
        out.push({
          index: out.length,
          tag: tag,
          role: role,
          text: text.slice(0, 120),
          placeholder: placeholder.slice(0, 120),
          selector: uniqueSel(el)
        });
      }
      return JSON.stringify({ok: true, title: document.title || '', elements: out});
    })()
    """#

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
