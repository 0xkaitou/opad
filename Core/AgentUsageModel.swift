import Foundation

/// The Omarchy 4.6 Agents status: one JSON file per coding-agent provider in `~/.local/state/omarchy/agents/usage/`
/// on the host, read over SSH and shown as a bar pill with a popover. Pure parsing and formatting; no network here.
/// Fields OPad has no use for (an account's email or name among them) are never decoded, so they are never kept or shown.
enum AgentUsage {
    /// Omarchy Waybar displays ONLY the crisp robot icon (never a trailing `%` readout); quota percentages live inside `AgentsPanel` and `accessibilityValue`.
    static let showsWaybarText = false
    static let remoteDirectory = "~/.local/state/omarchy/agents/usage"
    /// The bar pill's on/off switch (Settings › Appearance, Omarchy Menu › Style › Bar). On unless turned off.
    static let preference = "bar.agents"
    /// The `shell.json` bar module that places the pill (it shows there even before the host reports an agent).
    static let moduleID = "omarchy.agents"
    /// Omarchy 4.6 `omarchy.agents` bar glyph (`Panel.qml` `button.text`: nf-md-robot_happy).
    static let glyph = "\u{F16A3}"
    static let refreshGlyph = "\u{F0450}"
    static let maxFiles = 32
    static let maxFileBytes = 256 * 1024
    static let maxOutputBytes = 1024 * 1024
    static let timeoutSeconds = 8.0
    /// While a host is connected the pill refreshes this often; opening the popover or Refresh fetches at once.
    static let refreshSeconds = 60.0
    static let marker = "--opad-agent-usage--"
    static let warnPercent = 75.0
    static let errPercent = 90.0

    /// Prints each regular (non-symlink) `*.json` in the usage folder after a marker line, capped per file and in count.
    static let fetchCommand = #"""
sh -c 'd="$HOME/.local/state/omarchy/agents/usage"; [ -d "$d" ] || exit 0; n=0; for f in "$d"/*.json; do [ -f "$f" ] && [ ! -L "$f" ] || continue; n=$((n + 1)); [ "$n" -le 32 ] || break; printf "\n%s\n" "--opad-agent-usage--"; head -c 262144 "$f"; done'
"""#

    enum Tone: String, Equatable { case fg, warn, err }

    struct Limit: Decodable, Equatable {
        var label: String
        var title: String?
        var percent: Double
        var resetsAt: Date?

        init(label: String, title: String? = nil, percent: Double, resetsAt: Date? = nil) {
            self.label = label; self.title = title; self.percent = percent; self.resetsAt = resetsAt
        }

        private enum CodingKeys: String, CodingKey { case label, title, percent, resetsAt }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label = AgentUsage.text(c, .label) ?? ""
            title = AgentUsage.text(c, .title)
            percent = AgentUsage.normalizePercent(AgentUsage.number(c, .percent) ?? 0)
            resetsAt = AgentUsage.text(c, .resetsAt).flatMap(AgentUsage.date)
                ?? AgentUsage.number(c, .resetsAt).map(AgentUsage.epochDate)
        }

        var tone: Tone { AgentUsage.tone(percent) }
    }

    struct Day: Decodable, Equatable {
        var date: String
        var messageCount: Int
        private enum CodingKeys: String, CodingKey { case date, messageCount }
        init(date: String, messageCount: Int) { self.date = date; self.messageCount = messageCount }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            date = AgentUsage.text(c, .date) ?? ""
            messageCount = AgentUsage.int(c, .messageCount) ?? 0
        }
    }

    struct Agent: Decodable, Equatable, Identifiable {
        var id: String
        var name: String
        var updatedAt: Date?
        var ready = false
        var hasLocalStats = false
        var tierLabel: String?
        var usageStatusText: String?
        var authHelpText: String?
        var limits: [Limit] = []
        var limitsStale = false
        var todayPrompts = 0
        var todaySessions = 0
        var todayTotalTokens = 0
        var totalPrompts = 0
        var totalSessions = 0
        var recentDays: [Day] = []
        /// Model names seen in `modelUsage`, sorted; their numbers vary by provider and are not shown.
        var models: [String] = []
        /// `balance` as the host wrote it (a number or a short text), when it has one.
        var balance: String?

        init(id: String, name: String) { self.id = id; self.name = name }

        private enum CodingKeys: String, CodingKey {
            case id, name, updatedAt, ready, hasLocalStats, tierLabel, usageStatusText, authHelpText, limits, limitsStale
            case todayPrompts, todaySessions, todayTotalTokens, totalPrompts, totalSessions, recentDays, modelUsage, balance
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let rawID = AgentUsage.text(c, .id) ?? AgentUsage.text(c, .name) ?? ""
            guard !rawID.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "An agent needs an id or a name")
            }
            id = String(rawID.prefix(64))
            name = String((AgentUsage.text(c, .name) ?? rawID).prefix(64))
            updatedAt = AgentUsage.text(c, .updatedAt).flatMap(AgentUsage.date)
                ?? AgentUsage.number(c, .updatedAt).map(AgentUsage.epochDate)
            ready = (try? c.decodeIfPresent(Bool.self, forKey: .ready)) ?? false
            hasLocalStats = (try? c.decodeIfPresent(Bool.self, forKey: .hasLocalStats)) ?? false
            tierLabel = AgentUsage.text(c, .tierLabel).map { String($0.prefix(32)) }
            usageStatusText = AgentUsage.text(c, .usageStatusText).map { String($0.prefix(120)) }
            authHelpText = AgentUsage.text(c, .authHelpText).map { String($0.prefix(160)) }
            limits = ((try? c.decodeIfPresent([Lenient<Limit>].self, forKey: .limits)) ?? []).compactMap(\.value)
            limitsStale = (try? c.decodeIfPresent(Bool.self, forKey: .limitsStale)) ?? false
            todayPrompts = AgentUsage.int(c, .todayPrompts) ?? 0
            todaySessions = AgentUsage.int(c, .todaySessions) ?? 0
            todayTotalTokens = AgentUsage.int(c, .todayTotalTokens) ?? 0
            totalPrompts = AgentUsage.int(c, .totalPrompts) ?? 0
            totalSessions = AgentUsage.int(c, .totalSessions) ?? 0
            recentDays = ((try? c.decodeIfPresent([Lenient<Day>].self, forKey: .recentDays)) ?? []).compactMap(\.value)
            models = ((try? c.decodeIfPresent([String: Ignored].self, forKey: .modelUsage)) ?? [:]).keys.sorted()
            if let text = AgentUsage.text(c, .balance) { balance = String(text.prefix(32)) }
            else if let value = AgentUsage.number(c, .balance) { balance = AgentUsage.plain(value) }
        }

        /// True when the host reports this provider is awaiting login/authentication rather than connected.
        var needsAuth: Bool {
            if let help = authHelpText, !help.isEmpty { return true }
            if let status = usageStatusText?.lowercased() {
                let markers = [
                    "waiting for auth", "not signed in", "not logged in", "not connected",
                    "unauthenticated", "disconnected", "no credentials", "sign in", "log in"
                ]
                if markers.contains(where: { status.contains($0) }) { return true }
            }
            return false
        }

        /// Connected providers only: hides unauthenticated/waiting-for-auth providers (e.g. Codex/Cursor before login)
        /// while keeping signed-in providers with live limits or local stats visible.
        var isConnected: Bool { !needsAuth && (ready || hasLocalStats || !limits.isEmpty) }

        /// Active & connected agents shown in the Agents panel, summary counts, and bar pill.
        var isActive: Bool { isConnected }
        /// The fullest limit, which sets the agent's colour.
        var peakPercent: Double? { limits.map(\.percent).max() }
        var tone: Tone { peakPercent.map(AgentUsage.tone) ?? .fg }
    }

    struct Summary: Equatable {
        var todayTokens: Int
        var todayPrompts: Int
        var activeAgents: Int
        var peakPercent: Double?
        var tone: Tone { peakPercent.map(AgentUsage.tone) ?? .fg }
    }

    // MARK: Parsing

    /// The agents in a fetch's output: each marker-separated JSON object that decodes, active ones first, then by name.
    static func parse(_ stdout: String) -> [Agent] {
        var seen = Set<String>()
        let decoder = JSONDecoder()
        let agents = stdout.components(separatedBy: marker).prefix(maxFiles + 1).compactMap { chunk -> Agent? in
            let body = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.hasPrefix("{"), body.utf8.count <= maxFileBytes,
                  let agent = try? decoder.decode(Agent.self, from: Data(body.utf8)),
                  seen.insert(agent.id).inserted else { return nil }
            return agent
        }
        return agents.sorted { a, b in
            if a.isActive != b.isActive { return a.isActive }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    static func summary(_ agents: [Agent]) -> Summary {
        let active = agents.filter(\.isActive)
        return Summary(todayTokens: active.reduce(0) { $0 + $1.todayTotalTokens },
                       todayPrompts: active.reduce(0) { $0 + $1.todayPrompts },
                       activeAgents: active.count,
                       peakPercent: active.compactMap(\.peakPercent).max())
    }

    // MARK: Formatting

    /// Omarchy 4.6 collectors write `percent` as a `0.0...1.0` fraction (`0.91` = 91%), while some sources
    /// write `0...100`. Normalize both into `0...100` clamped.
    static func normalizePercent(_ raw: Double) -> Double {
        guard raw.isFinite, raw > 0 else { return 0 }
        let scaled = raw <= 1.0 ? raw * 100.0 : raw
        return min(100, scaled)
    }

    static func tone(_ percent: Double) -> Tone {
        percent >= errPercent ? .err : (percent >= warnPercent ? .warn : .fg)
    }

    /// 950, 12.3K, 1.2M, 3.4B.
    static func tokens(_ count: Int) -> String {
        let n = Double(max(0, count))
        func short(_ v: Double, _ unit: String) -> String {
            let text = v >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v)
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + unit
        }
        if n >= 1_000_000_000 { return short(n / 1_000_000_000, "B") }
        if n >= 1_000_000 { return short(n / 1_000_000, "M") }
        if n >= 1_000 { return short(n / 1_000, "K") }
        return String(Int(n))
    }

    /// Time left until `date`: "45m", "2h 14m", "3d 4h", "now" once it has passed.
    static func countdown(to date: Date, now: Date = Date()) -> String {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        guard minutes > 0 else { return "now" }
        let days = minutes / 1440, hours = (minutes % 1440) / 60, mins = minutes % 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h" }
        return "\(mins)m"
    }

    static func percentText(_ percent: Double) -> String { "\(Int(percent.rounded()))%" }

    /// One limit's line: "5h · 34% · resets 2h 14m".
    static func limitLine(_ limit: Limit, now: Date = Date()) -> String {
        var parts = [limit.label.isEmpty ? (limit.title ?? "Limit") : limit.label, percentText(limit.percent)]
        if let reset = limit.resetsAt { parts.append("resets " + countdown(to: reset, now: now)) }
        return parts.joined(separator: " · ")
    }

    /// An agent's today line: "12 prompts · 340K tokens".
    static func todayLine(_ agent: Agent) -> String {
        "\(agent.todayPrompts) \(agent.todayPrompts == 1 ? "prompt" : "prompts") · \(tokens(agent.todayTotalTokens)) tokens"
    }

    /// The pill's compact status: the fullest limit's percent, else today's tokens, else nothing (glyph alone).
    static func pillText(_ agents: [Agent]) -> String {
        let s = summary(agents)
        if let peak = s.peakPercent { return percentText(peak) }
        if s.todayTokens > 0 { return tokens(s.todayTokens) }
        return ""
    }

    /// The pill shows when it is switched on and either the bar layout places it or the host reports an active agent.
    static func showsPill(enabled: Bool, placed: Bool, agents: [Agent]) -> Bool {
        enabled && (placed || agents.contains(where: \.isActive))
    }

    // MARK: Lenient decoding helpers

    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    private struct Ignored: Decodable { init(from decoder: Decoder) throws {} }

    fileprivate static func text<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> String? {
        guard let raw = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
    fileprivate static func number<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let d = try? c.decodeIfPresent(Double.self, forKey: key), d.isFinite { return d }
        if let s = text(c, key), let d = Double(s), d.isFinite { return d }
        return nil
    }
    fileprivate static func int<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        guard let d = number(c, key), d >= 0, d < 1e15 else { return nil }
        return Int(d)
    }
    fileprivate static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
    /// Seconds or milliseconds since 1970.
    fileprivate static func epochDate(_ v: Double) -> Date {
        Date(timeIntervalSince1970: v > 100_000_000_000 ? v / 1000 : v)
    }
    fileprivate static func plain(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v)
    }
}
