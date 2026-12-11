import Foundation

/// Outcome of reading `omarchy-pad.json` on launch. The app never stops on a bad file: it keeps whatever
/// sections still decode, falls back to stock defaults for the rest, and keeps a copy of the original.
struct ConfigLoadResult {
    var config: Config
    /// Human-readable one-liner for a toast; nil when the file loaded cleanly (or does not exist).
    var issue: String?
    /// Where a copy of the unreadable original was saved, if one was needed.
    var backup: URL?
}

extension Config {
    static let fileName = "omarchy-pad.json"

    /// Never throws and never modifies `omarchy-pad.json`. A missing or empty file is the clean stock config.
    /// Malformed JSON, or a section that does not decode or validate, drops only that part and keeps a
    /// `.bak` copy beside the original so a later save cannot destroy a hand-edited file.
    static func loadResilient(at dir: URL) -> ConfigLoadResult {
        let file = dir.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return ConfigLoadResult(config: Config()) }
        guard let data = try? Data(contentsOf: file) else {
            return ConfigLoadResult(config: Config(), issue: "Check \(fileName): it could not be read")
        }
        if let config = try? decode(data) { return ConfigLoadResult(config: config) }

        let backup = backUp(file, data: data)
        let note = backup.map { " Original kept as \($0.lastPathComponent)." } ?? ""
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ConfigLoadResult(config: Config(), issue: "Check \(fileName): not valid JSON, using stock defaults." + note, backup: backup)
        }
        var kept = object
        var dropped: [String] = []
        // Drop every top-level section that cannot decode on its own.
        for key in object.keys.sorted() {
            guard let single = try? JSONSerialization.data(withJSONObject: [key: object[key] as Any]),
                  (try? JSONDecoder().decode(Config.self, from: single)) == nil else { continue }
            kept[key] = nil
            dropped.append(key)
        }
        // Then drop sections that decode but fail validation (duplicate hosts, bad control URL, ...).
        for key in ["hosts", "guiApps", "tailscale", "tailnet"] where kept[key] != nil {
            if let trial = try? JSONSerialization.data(withJSONObject: kept), (try? decode(trial)) != nil { break }
            kept[key] = nil
            dropped.append(key)
        }
        if let final = try? JSONSerialization.data(withJSONObject: kept), let config = try? decode(final) {
            let list = dropped.isEmpty ? "some settings" : dropped.joined(separator: ", ")
            return ConfigLoadResult(config: config, issue: "Check \(fileName): ignored \(list), using stock defaults for it." + note, backup: backup)
        }
        return ConfigLoadResult(config: Config(), issue: "Check \(fileName): using stock defaults." + note, backup: backup)
    }

    /// Copies `file` to `omarchy-pad.json.bak`, or `.bak2`, `.bak3`... when a different backup is already there.
    @discardableResult static func backUp(_ file: URL, data: Data) -> URL? {
        let dir = file.deletingLastPathComponent()
        for n in 1...9 {
            let target = dir.appendingPathComponent(file.lastPathComponent + (n == 1 ? ".bak" : ".bak\(n)"))
            if let existing = try? Data(contentsOf: target) {
                if existing == data { return target }
                continue
            }
            return (try? data.write(to: target, options: .atomic)) != nil ? target : nil
        }
        return nil
    }
}

/// Plain-language messages for actions that need configuration a first-time user does not have yet.
/// Pure strings so every empty state is unit-tested and phrased like stock Omarchy: say what is missing and where to set it.
enum FirstRunAdvice {
    static let settingsHint = "⌥ , opens Settings / Hosts"

    static func needsHost(for what: String) -> String { "\(what) runs over SSH. Add a host first (\(settingsHint))" }
    static let clipboardNotConfigured = "Universal Clipboard isn't set up — ⌥ , → Universal Clipboard"
    static let dictationOnDevice = "On-device dictation"

    /// True when no SSH host is configured, so SSH-backed actions cannot start.
    static func hostless(_ config: Config) -> Bool { (config.hosts ?? []).isEmpty }
}
