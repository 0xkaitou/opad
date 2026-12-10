import Foundation

struct BarPreferences: Codable, Equatable {
    /// Upstream `bar.background`: "none" (stock, transparent), "opaque" or "glassy" (see `BarBackground`).
    var background: String?
    /// "top" (default) or "bottom" (see `BarPosition`).
    var position: String?
    /// The bar is hidden (Style > Bar, ⌥⇧⌃Space). Kept across relaunches.
    var hidden: Bool?
    /// Omarchy 4.6 `bar.layout`: the modules in each of the five zones (see `BarZoneLayout`). Nil is the stock bar.
    var layout: BarZoneLayout?
}

/// Lenient per field, like `DockConfig`: a wrong-typed value falls back to its default instead of rejecting the whole
/// `omarchy-pad.json`. Unknown strings are already tolerated by `BarPosition.normalized` / `BarBackground.normalized`.
extension BarPreferences {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        background = try? c.decodeIfPresent(String.self, forKey: .background)
        position = try? c.decodeIfPresent(String.self, forKey: .position)
        hidden = try? c.decodeIfPresent(Bool.self, forKey: .hidden)
        layout = try? c.decodeIfPresent(BarZoneLayout.self, forKey: .layout)
    }
}

/// Drop-in reader for upstream Omarchy's `shell.json` (`Documents/shell.json`).
/// Only mapped keys are read; everything else (plugins, ...) is ignored.
/// Values already set in `omarchy-pad.json` win unless shell.json is the newer file (`shellWins`); OPad writes shell.json
/// back only through `merged(into:_:)`, which keeps every key it does not own.
enum ShellJSON {
    static let fileName = "shell.json"

    /// Returns `config` with every unset field filled from the upstream document. Unreadable input leaves `config` unchanged.
    static func apply(_ data: Data, to config: Config) -> Config {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return config }
        var out = config

        if let bar = root["bar"] as? [String: Any] {
            var b = out.bar ?? BarPreferences()
            if b.background == nil, let bg = bar["background"] as? String, !bg.isEmpty { b.background = bg.lowercased() }
            if b.position == nil, let pos = bar["position"] as? String, !pos.isEmpty { b.position = pos.lowercased() }
            if b.layout == nil, let layout = BarZoneLayout.parse(bar["layout"]) { b.layout = layout }
            if b != (out.bar ?? BarPreferences()) || out.bar != nil { out.bar = b }
        }

        if let dock = root["dock"] as? [String: Any] {
            var d = out.dock ?? DockConfig()
            if d.position == nil, let v = dock["position"] as? String { d.position = v.lowercased() }
            if d.visibility == nil, let v = dock["visibility"] as? String { d.visibility = v.lowercased() }
            if d.autohide == nil, let v = dock["autohide"] as? Bool { d.autohide = v }
            if d.background == nil, let v = dock["background"] as? String { d.background = v.lowercased() }
            if d.backdrop == nil, let v = dock["backdrop"] as? Bool { d.backdrop = v }
            if d.pinned == nil, let v = dock["pinned"] as? [Any] {
                d.pinned = v.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["id"] as? String) }
            }
            out.dock = d
        }

        var lock = out.lock ?? LockConfig()
        let idle = root["idle"] as? [String: Any]
        let lockSection = root["lock"] as? [String: Any]
        if lock.afterMinutes == nil {
            if let m = number(lockSection?["afterMinutes"]) ?? number(lockSection?["minutes"]) {
                lock.afterMinutes = max(0, m)
            } else if let s = number(lockSection?["timeout"]) ?? number(idle?["lock"]) {
                lock.afterMinutes = s <= 0 ? 0 : (s + 59) / 60
            }
        }
        if lock.biometric == nil, let v = lockSection?["biometric"] as? Bool { lock.biometric = v }
        if lock.lockOnScreensaverWake == nil,
           let v = (lockSection?["lockOnScreensaverWake"] as? Bool) ?? (lockSection?["onScreensaverWake"] as? Bool) {
            lock.lockOnScreensaverWake = v
        }
        if lockSection != nil || idle?["lock"] != nil { out.lock = lock }

        if let wm = root["wm"] as? [String: Any] {
            var w = out.wm ?? WMPreferences()
            if w.leader == nil, let v = wm["leader"] as? String,
               let leader = try? JSONDecoder().decode(WMLeader.self, from: Data("\"\(v)\"".utf8)) { w.leader = leader }
            if w.graveAsEscape == nil, let v = wm["graveAsEscape"] as? Bool { w.graveAsEscape = v }
            if w.workspaceTransition == nil, let v = wm["workspaceTransition"] as? String { w.workspaceTransition = v }
            if w.workspaceLayout == nil, let v = wm["workspaceLayout"] as? String { w.workspaceLayout = v }
            if w.windowOpacity == nil, let v = wm["windowOpacity"] as? String { w.windowOpacity = v }
            out.wm = w
        }
        return out
    }

    /// `idle.screensaver` in seconds (0 = never), the value OPad keeps in its screensaver preference, not the config.
    static func screensaverSeconds(_ data: Data) -> Int? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let seconds = number((root["idle"] as? [String: Any])?["screensaver"]) else { return nil }
        return max(0, seconds)
    }

    private static func number(_ any: Any?) -> Int? {
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.intValue }
        return nil
    }

    /// `loadResilient` plus the upstream drop-in. A missing or broken shell.json never blocks launch.
    static func load(at dir: URL) -> ConfigLoadResult {
        var result = Config.loadResilient(at: dir)
        let shellURL = dir.appendingPathComponent(fileName)
        if let data = try? Data(contentsOf: shellURL) {
            let newer = shellWins(shellModified: modified(shellURL), configModified: modified(dir.appendingPathComponent(Config.fileName)))
            result.config = apply(data, to: newer ? clearingShellKeys(data, from: result.config) : result.config)
        }
        return result
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
