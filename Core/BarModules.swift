import Foundation

/// The five zones of the bar (Omarchy 4.6 `bar.layout`). `centerBegin` hangs off the clock's left edge and `centerEnd`
/// off its right edge, so `center` stays dead centre.
enum BarZone: String, CaseIterable, Codable, Sendable {
    case left, centerBegin, center, centerEnd, right
}

/// An upstream `type: "command"` module: a shell command run on the connected host every `interval` seconds, printing
/// plain text or Waybar JSON (`{"text","tooltip","class"}`). It is drawn in the zone it is listed in.
struct BarCommandModule: Equatable, Sendable {
    var id: String
    var exec: String
    var interval: Int?
    var tooltip: String?
    var onClick: String?

    /// The widget runner's definition. `returnType: "auto"` takes JSON when the output is a JSON object, else plain text.
    var definition: WaybarWidgetDefinition {
        WaybarWidgetDefinition(name: id, exec: exec, returnType: BarCommandModule.autoReturnType, interval: interval,
                               onClick: onClick, onClickRight: nil, format: nil, host: nil)
    }
    static let autoReturnType = "auto"
}

/// One entry of a bar zone.
enum BarModule: Equatable, Sendable {
    case menu
    case workspaces
    /// The indicator cluster. `items` picks and orders the indicators shown (all of them when nil); `alwaysShow` keeps
    /// the listed ones on the bar, dimmed, while they are idle.
    case indicators(items: [String]?, alwaysShow: Bool)
    case clock
    case tray
    case audio
    case network
    case power
    /// Omarchy 4.6 `omarchy.agents`: the coding-agent usage pill.
    case agents
    case spacer(Double)
    /// `custom/<name>`: a widget registered over the control API, or a Waybar custom module of that name.
    case custom(String)
    case command(BarCommandModule)

    static let defaultSpacer: Double = 8

    var id: String {
        switch self {
        case .menu: return "omarchy.menu"
        case .workspaces: return "omarchy.workspaces"
        case .indicators: return "omarchy.indicators"
        case .clock: return "omarchy.clock"
        case .tray: return "omarchy.tray"
        case .audio: return "omarchy.audio"
        case .network: return "omarchy.network"
        case .power: return "omarchy.power"
        case .agents: return AgentUsage.moduleID
        case .spacer: return "omarchy.spacer"
        case let .custom(name): return "custom/" + name
        case let .command(module): return module.id
        }
    }

    /// Reads a module from a string (`"omarchy.clock"`, `"custom/vpn"`) or an object (`{"id": ..., ...}`).
    /// Unknown modules give nil and are skipped.
    static func parse(_ any: Any) -> BarModule? {
        if let name = any as? String { return named(name, options: [:]) }
        guard let object = any as? [String: Any] else { return nil }
        let type = (object["type"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        if type == "command" {
            guard let id = (object["id"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty,
                  let exec = (object["exec"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !exec.isEmpty else { return nil }
            return .command(BarCommandModule(id: id, exec: exec, interval: number(object["interval"]).map { Int($0.rounded()) },
                                             tooltip: nonEmpty(object["tooltip"]), onClick: nonEmpty(object["onClick"]) ?? nonEmpty(object["on-click"])))
        }
        guard let name = nonEmpty(object["id"]) ?? nonEmpty(object["type"]) else { return nil }
        return named(name, options: object)
    }

    private static func named(_ raw: String, options: [String: Any]) -> BarModule? {
        let name = raw.trimmingCharacters(in: .whitespaces)
        if name.lowercased().hasPrefix("custom/") {
            let rest = String(name.dropFirst("custom/".count))
            return rest.isEmpty ? nil : .custom(rest)
        }
        switch name.lowercased() {
        case "omarchy.menu", "omarchy.launcher": return .menu
        case "omarchy.workspaces": return .workspaces
        case "omarchy.indicators":
            let items = (options["items"] as? [Any])?.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return .indicators(items: items, alwaysShow: options["alwaysShow"] as? Bool ?? false)
        case "omarchy.clock": return .clock
        case "omarchy.tray": return .tray
        case "omarchy.audio": return .audio
        case "omarchy.network": return .network
        case "omarchy.power", "omarchy.battery": return .power
        case "omarchy.agents": return .agents
        case "omarchy.spacer": return .spacer(max(0, min(200, number(options["size"]) ?? defaultSpacer)))
        default: return nil
        }
    }

    /// The JSON form, as `parse` reads it.
    var json: Any {
        switch self {
        case let .indicators(items, alwaysShow):
            guard items != nil || alwaysShow else { return id }
            var o: [String: Any] = ["id": id]
            if let items { o["items"] = items }
            if alwaysShow { o["alwaysShow"] = true }
            return o
        case let .spacer(size): return ["id": id, "size": size]
        case let .command(m):
            var o: [String: Any] = ["id": m.id, "type": "command", "exec": m.exec]
            if let v = m.interval { o["interval"] = v }
            if let v = m.tooltip { o["tooltip"] = v }
            if let v = m.onClick { o["onClick"] = v }
            return o
        default: return id
        }
    }

    private static func nonEmpty(_ any: Any?) -> String? {
        guard let s = (any as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }
    private static func number(_ any: Any?) -> Double? {
        guard let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }
}

/// `bar.layout`: which modules sit in each zone, in order. A layout that is present replaces the stock one whole; a zone
/// it leaves out is empty, as in Waybar.
struct BarZoneLayout: Equatable, Sendable {
    var left: [BarModule] = []
    var centerBegin: [BarModule] = []
    var center: [BarModule] = []
    var centerEnd: [BarModule] = []
    var right: [BarModule] = []

    /// Today's bar: launcher and workspaces left, the indicators hanging off the centred clock, then the tray drawer,
    /// audio, network and battery right.
    static let standard = BarZoneLayout(left: [.menu, .workspaces], centerBegin: [.indicators(items: nil, alwaysShow: false)],
                                        center: [.clock], centerEnd: [], right: [.tray, .audio, .network, .power])

    subscript(zone: BarZone) -> [BarModule] {
        get {
            switch zone {
            case .left: return left
            case .centerBegin: return centerBegin
            case .center: return center
            case .centerEnd: return centerEnd
            case .right: return right
            }
        }
        set {
            switch zone {
            case .left: left = newValue
            case .centerBegin: centerBegin = newValue
            case .center: center = newValue
            case .centerEnd: centerEnd = newValue
            case .right: right = newValue
            }
        }
    }

    /// The layout in force: the configured one, or the stock bar when none is set or it names no module at all.
    static func effective(_ configured: BarZoneLayout?) -> BarZoneLayout {
        guard let configured, BarZone.allCases.contains(where: { !configured[$0].isEmpty }) else { return standard }
        return configured
    }

    /// Reads a `bar.layout` object. Anything that is not an object gives nil.
    static func parse(_ any: Any?) -> BarZoneLayout? {
        guard let object = any as? [String: Any] else { return nil }
        var out = BarZoneLayout()
        for zone in BarZone.allCases {
            out[zone] = (object[zone.rawValue] as? [Any])?.compactMap(BarModule.parse) ?? []
        }
        return out
    }

    var json: [String: Any] {
        var o: [String: Any] = [:]
        for zone in BarZone.allCases { o[zone.rawValue] = self[zone].map(\.json) }
        return o
    }

    var all: [BarModule] { BarZone.allCases.flatMap { self[$0] } }
    var commandModules: [BarCommandModule] { all.compactMap { if case let .command(m) = $0 { return m }; return nil } }
    /// Widget names drawn in a zone of their own, so the tray drawer leaves them out.
    var placedWidgetNames: Set<String> {
        Set(all.compactMap {
            switch $0 {
            case let .custom(name): return name.lowercased()
            case let .command(m): return m.id.lowercased()
            default: return nil
            }
        })
    }
}

extension BarZoneLayout: Codable {
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(JSONValue.self)
        self = BarZoneLayout.parse(raw.any) ?? BarZoneLayout()
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(JSONValue(any: json))
    }
}

/// A JSON value carried through Codable, for keys read with `JSONSerialization` rules.
enum JSONValue: Codable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(v): try c.encode(v)
        case let .number(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .array(v): try c.encode(v)
        case let .object(v): try c.encode(v)
        }
    }
    init(any: Any) {
        if let n = any as? NSNumber {
            self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        } else if let s = any as? String { self = .string(s) }
        else if let a = any as? [Any] { self = .array(a.map(JSONValue.init(any:))) }
        else if let o = any as? [String: Any] { self = .object(o.mapValues(JSONValue.init(any:))) }
        else { self = .null }
    }
    var any: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(v): return NSNumber(value: v)
        case let .number(v): return NSNumber(value: v)
        case let .string(v): return v
        case let .array(v): return v.map(\.any)
        case let .object(v): return v.mapValues(\.any)
        }
    }
}

// MARK: - Indicators and the widget registry

/// A theme colour role for a bar entry.
enum BarTint: String, CaseIterable, Codable, Sendable {
    case fg, muted, accent, ok, warn, err
    static func parse(_ raw: String?) -> BarTint? {
        switch (raw ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "fg", "default", "normal": return .fg
        case "muted", "dim", "fgmuted": return .muted
        case "accent": return .accent
        case "ok", "good", "green": return .ok
        case "warn", "warning", "yellow": return .warn
        case "err", "error", "critical", "red": return .err
        default: return nil
        }
    }
}

/// One entry of the indicator cluster, or a registered widget drawn in a zone: a glyph and/or a short text.
struct BarIndicator: Equatable, Sendable, Identifiable {
    var id: String
    var glyph: String?
    var text: String?
    var tint: BarTint = .fg
    var visible = true
    var tooltip: String?
    /// A palette action run on tap (`wm.run`), or one of `BarIndicators`' built-in actions. Nil is display-only.
    var action: String?
    /// Drawn as a small dot of this diameter instead of a glyph (reconnecting, hidden scratchpad).
    var dot: Double?
    /// A registered widget's zone; nil puts it in the indicator cluster.
    var zone: BarZone?

    var accessibilityIdentifier: String { "waybar-\(id)-indicator" }
}

/// The built-in indicators, in the order the bar has always shown them.
enum BarIndicators {
    static let dictation = "dictation", webMic = "web-mic", hostRecording = "host-recording", agentLook = "agent-look",
               dnd = "dnd", stayAwake = "stay-awake", reconnecting = "reconnecting", scratchpad = "scratchpad"
    static let order = [dictation, webMic, hostRecording, agentLook, dnd, stayAwake, reconnecting, scratchpad]

    /// Actions only the bar itself can carry out (they need a live object, not a palette action).
    static let revealWebMicAction = "bar.reveal-web-mic"
    static let toggleStayAwakeAction = "bar.toggle-stay-awake"

    struct State: Equatable {
        var dictationListening = false
        var webMic: WebMicIndicator?
        var hostRecording = false
        var hostRecordAction = ""
        var agentLooking = false
        var doNotDisturb = false
        var stayAwake = false
        var reconnecting = false
        var scratchpadHidden = false
    }

    /// Every built-in entry, visible or not, in bar order.
    static func builtIn(_ s: State) -> [BarIndicator] {
        let mic: (glyph: String, tint: BarTint, label: String) = {
            switch s.webMic {
            case .live?: return (BarGlyph.mic, .fg, "Page microphone live")
            case .mutedByDictation?: return (BarGlyph.micOff, .err, "Page microphone muted for dictation")
            default: return (BarGlyph.micOff, .muted, "Page microphone muted")
            }
        }()
        return [
            BarIndicator(id: dictation, glyph: BarGlyph.mic, tint: .err, visible: s.dictationListening, tooltip: "Dictation listening", action: "voice-dictation"),
            BarIndicator(id: webMic, glyph: mic.glyph, tint: mic.tint, visible: s.webMic != nil, tooltip: mic.label, action: revealWebMicAction),
            BarIndicator(id: hostRecording, glyph: BarGlyph.recordDot, tint: .err, visible: s.hostRecording, tooltip: "Host screen recording", action: s.hostRecordAction),
            BarIndicator(id: agentLook, glyph: BarGlyph.eye, tint: .accent, visible: s.agentLooking, tooltip: "An agent is looking"),
            BarIndicator(id: dnd, glyph: BarGlyph.bellOff, tint: .fg, visible: s.doNotDisturb, tooltip: "Do Not Disturb", action: "toggle-dnd"),
            BarIndicator(id: stayAwake, glyph: BarGlyph.awake, tint: .fg, visible: s.stayAwake, tooltip: "Stay awake", action: toggleStayAwakeAction),
            BarIndicator(id: reconnecting, tint: .warn, visible: s.reconnecting, tooltip: "Reconnecting", dot: 4),
            BarIndicator(id: scratchpad, tint: .muted, visible: s.scratchpadHidden, tooltip: "Scratchpad hidden", dot: 3),
        ]
    }

    /// The entries `omarchy.indicators` draws: the built-ins then registered indicators, picked and ordered by `items`
    /// when given. Idle entries are left out, unless `alwaysShow` keeps them (dimmed).
    static func shown(builtIn: [BarIndicator], registered: [BarIndicator], items: [String]?, alwaysShow: Bool) -> [BarIndicator] {
        var all = builtIn + registered.filter { $0.zone == nil }
        if let items {
            let byId = Dictionary(all.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            all = items.compactMap { byId[$0.lowercased()] }
        }
        return all.compactMap { entry in
            if entry.visible { return entry }
            guard alwaysShow else { return nil }
            var dimmed = entry
            dimmed.tint = .muted
            return dimmed
        }
    }
}

/// Widgets added at run time (`POST /v1/bar/widget`, `opad-ctl bar-widget`): indicators in the cluster, or entries in a
/// zone (`custom/<id>` in a layout draws one in place). Kept for the session; a tool re-registers after a relaunch.
struct BarWidgetRegistry: Equatable {
    private(set) var entries: [BarIndicator] = []
    static let maxEntries = 32

    enum Failure: Error, Equatable {
        case reserved(String), unknown(String), full
        var message: String {
            switch self {
            case let .reserved(id): return "\(id) is a built-in indicator"
            case let .unknown(id): return "no widget \(id)"
            case .full: return "at most \(BarWidgetRegistry.maxEntries) widgets"
            }
        }
        var status: Int {
            switch self {
            case .reserved: return 409
            case .unknown: return 404
            case .full: return 429
            }
        }
    }

    func entry(_ id: String) -> BarIndicator? { entries.first { $0.id.lowercased() == id.lowercased() } }
    func zoned(_ zone: BarZone) -> [BarIndicator] { entries.filter { $0.zone == zone } }

    /// Adds a widget, or replaces the one with its id.
    mutating func register(_ entry: BarIndicator) -> Result<BarIndicator, Failure> {
        guard !BarIndicators.order.contains(entry.id.lowercased()) else { return .failure(.reserved(entry.id)) }
        if let i = entries.firstIndex(where: { $0.id.lowercased() == entry.id.lowercased() }) {
            entries[i] = entry
        } else {
            guard entries.count < Self.maxEntries else { return .failure(.full) }
            entries.append(entry)
        }
        return .success(entry)
    }

    @discardableResult
    mutating func unregister(_ id: String) -> Bool {
        let before = entries.count
        entries.removeAll { $0.id.lowercased() == id.lowercased() }
        return entries.count != before
    }

    mutating func apply(_ request: BarWidgetRequest) -> Result<BarIndicator?, Failure> {
        switch request.op {
        case .remove:
            return unregister(request.id) ? .success(nil) : .failure(.unknown(request.id))
        case .register:
            var entry = BarIndicator(id: request.id)
            request.patch(&entry)
            return register(entry).map { Optional($0) }
        case .update:
            guard BarIndicators.order.contains(request.id.lowercased()) == false else { return .failure(.reserved(request.id)) }
            guard var entry = entry(request.id) else { return .failure(.unknown(request.id)) }
            request.patch(&entry)
            return register(entry).map { Optional($0) }
        }
    }
}

/// A checked `POST /v1/bar/widget` body.
struct BarWidgetRequest: Equatable, Sendable {
    enum Op: String, Sendable { case register, update, remove }
    var op: Op
    var id: String
    var glyph: String?
    var text: String?
    var tint: BarTint?
    var visible: Bool?
    var tooltip: String?
    var action: String?
    var zone: BarZone?

    func patch(_ entry: inout BarIndicator) {
        if let glyph { entry.glyph = glyph.isEmpty ? nil : glyph }
        if let text { entry.text = text.isEmpty ? nil : text }
        if let tint { entry.tint = tint }
        if let visible { entry.visible = visible }
        if let tooltip { entry.tooltip = tooltip.isEmpty ? nil : tooltip }
        if let action { entry.action = action.isEmpty ? nil : action }
        if let zone { entry.zone = zone }
    }

    /// Glyph names a caller may use instead of the character itself.
    static let glyphNames: [String: String] = [
        "mic": BarGlyph.mic, "mic-off": BarGlyph.micOff, "eye": BarGlyph.eye, "bell-off": BarGlyph.bellOff,
        "record": BarGlyph.recordDot, "wifi": BarGlyph.wifi, "cast": BarGlyph.cast, "server": BarGlyph.server,
        "info": BarGlyph.info, "alert": BarGlyph.alertCircle, "check": BarGlyph.check, "web": BarGlyph.web,
        "clipboard": BarGlyph.clipboard, "console": BarGlyph.console, "shield": BarGlyph.shield, "cog": BarGlyph.cog,
        "pin": BarGlyph.pin, "refresh": BarGlyph.refresh, "upload": BarGlyph.upload, "headphones": BarGlyph.headphones,
        "lan": BarGlyph.lan, "awake": BarGlyph.awake,
    ]

    static func parse(_ object: [String: Any]) -> Result<BarWidgetRequest, ControlAction.Bad> {
        func str(_ k: String) -> String? { (object[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        let opRaw = str("op")?.lowercased() ?? "register"
        guard let op = Op(rawValue: opRaw == "add" ? "register" : opRaw == "delete" ? "remove" : opRaw) else {
            return .failure(.init(message: "op must be register, update or remove"))
        }
        guard let id = str("id"), !id.isEmpty else { return .failure(.init(message: "id is required")) }
        guard id.count <= 64, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else {
            return .failure(.init(message: "id must be 1 to 64 letters, digits, dot, dash or underscore"))
        }
        var request = BarWidgetRequest(op: op, id: id)
        guard op != .remove else { return .success(request) }
        if let raw = str("glyph") {
            if raw.isEmpty { request.glyph = "" }
            else if let named = glyphNames[raw.lowercased()] { request.glyph = named }
            else if raw.count <= 2 { request.glyph = raw }
            else { return .failure(.init(message: "glyph must be a glyph name or one character")) }
        }
        if let text = str("text") { request.text = String(text.prefix(40)) }
        if let raw = str("tint") {
            guard let tint = BarTint.parse(raw) else { return .failure(.init(message: "tint must be fg, muted, accent, ok, warn or err")) }
            request.tint = tint
        }
        if let visible = object["visible"] as? Bool { request.visible = visible }
        if let tooltip = str("tooltip") { request.tooltip = String(tooltip.prefix(200)) }
        if let action = str("action") { request.action = String(action.prefix(200)) }
        if let raw = str("zone"), !raw.isEmpty {
            guard let zone = BarZone(rawValue: raw) ?? BarZone.allCases.first(where: { $0.rawValue.lowercased() == raw.lowercased() }) else {
                return .failure(.init(message: "zone must be left, centerBegin, center, centerEnd or right"))
            }
            request.zone = zone
        }
        if op == .register, (request.glyph ?? "").isEmpty, (request.text ?? "").isEmpty {
            return .failure(.init(message: "glyph or text is required"))
        }
        return .success(request)
    }
}
