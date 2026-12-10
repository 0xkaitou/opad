import Foundation

/// Strips JSONC comments (`//`, `/* ... */`) and trailing commas outside string literals.
enum JSONC {
    static func stripComments(_ source: String) -> String {
        let chars = Array(source)
        let count = chars.count
        var noComments: [Character] = []
        noComments.reserveCapacity(count)

        var i = 0
        var inString = false
        var escaped = false

        while i < count {
            let c = chars[i]
            if inString {
                noComments.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if c == "\"" {
                inString = true
                noComments.append(c)
                i += 1
                continue
            }

            if c == "/", i + 1 < count {
                let next = chars[i + 1]
                if next == "/" {
                    i += 2
                    while i < count && chars[i] != "\n" && chars[i] != "\r" {
                        i += 1
                    }
                    continue
                } else if next == "*" {
                    i += 2
                    while i + 1 < count && !(chars[i] == "*" && chars[i + 1] == "/") {
                        if chars[i] == "\n" { noComments.append("\n") }
                        i += 1
                    }
                    i = min(count, i + 2)
                    continue
                }
            }

            noComments.append(c)
            i += 1
        }

        return stripTrailingCommas(noComments)
    }

    private static func stripTrailingCommas(_ chars: [Character]) -> String {
        let count = chars.count
        var output: [Character] = []
        output.reserveCapacity(count)

        var i = 0
        var inString = false
        var escaped = false

        while i < count {
            let c = chars[i]
            if inString {
                output.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if c == "\"" {
                inString = true
                output.append(c)
                i += 1
                continue
            }

            if c == "," {
                var lookahead = i + 1
                while lookahead < count && chars[lookahead].isWhitespace {
                    lookahead += 1
                }
                if lookahead < count && (chars[lookahead] == "}" || chars[lookahead] == "]") {
                    i += 1
                    continue
                }
            }

            output.append(c)
            i += 1
        }

        return String(output)
    }
}

struct WaybarHostPreferences: Codable, Equatable {
    var `import`: Bool?
}

struct WaybarWidgetDefinition: Codable, Equatable, Identifiable {
    var name: String
    var exec: String
    var returnType: String?
    var interval: Int?
    var onClick: String?
    var onClickRight: String?
    var format: String?
    var host: String?

    enum CodingKeys: String, CodingKey {
        case name
        case exec
        case returnType = "return-type"
        case interval
        case onClick = "on-click"
        case onClickRight = "on-click-right"
        case format
        case host
    }

    static let minimumInterval = 2
    static let defaultInterval = 10
    static let maxOutputBytes = 4096
    static let commandTimeoutSeconds: Double = 5

    var canonicalName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("custom/") {
            return String(trimmed.dropFirst("custom/".count))
        }
        return trimmed
    }

    var moduleKey: String { "custom/" + canonicalName }
    var id: String { moduleKey }
    var effectiveInterval: Int { max(Self.minimumInterval, interval ?? Self.defaultInterval) }
    var expectsJSON: Bool { returnType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "json" }
}

/// Supports `"widgets": [...]` (array) and `"widgets": { "telemetry": false, "items": [...] }` in `omarchy-pad.json`.
struct WidgetsConfig: Codable, Equatable {
    var telemetry: Bool?
    var items: [WaybarWidgetDefinition]

    init(telemetry: Bool? = nil, items: [WaybarWidgetDefinition] = []) {
        self.telemetry = telemetry
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case telemetry
        case items
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let array = try? single.decode([WaybarWidgetDefinition].self) {
            self.telemetry = nil
            self.items = array
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.telemetry = try container.decodeIfPresent(Bool.self, forKey: .telemetry)
        self.items = try container.decodeIfPresent([WaybarWidgetDefinition].self, forKey: .items) ?? []
    }

    func encode(to encoder: Encoder) throws {
        if telemetry == nil {
            var single = encoder.singleValueContainer()
            try single.encode(items)
        } else {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(telemetry, forKey: .telemetry)
            if !items.isEmpty {
                try container.encode(items, forKey: .items)
            }
        }
    }
}

enum WaybarWidgetTone: String, Equatable, Codable {
    case fg
    case ok
    case warn
    case err
    case muted

    static func from(waybarClass raw: String?) -> Self {
        guard let raw else { return .fg }
        let tokens = raw.lowercased().split { $0.isWhitespace || $0 == "," }.map(String.init)
        return from(classes: tokens)
    }

    static func from(classes: [String]) -> Self {
        let lower = classes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if lower.contains(where: { $0 == "err" || $0 == "error" || $0 == "critical" }) { return .err }
        if lower.contains(where: { $0 == "warn" || $0 == "warning" }) { return .warn }
        if lower.contains(where: { $0 == "ok" || $0 == "good" }) { return .ok }
        return .fg
    }
}

struct WaybarWidgetOutput: Equatable {
    var text: String
    var tooltip: String?
    var tone: WaybarWidgetTone
    var percentage: Int?
    var rawClass: String?
}

struct WaybarWidgetState: Equatable {
    var output: WaybarWidgetOutput?
    var consecutiveFailures: Int = 0
    var lastError: String?

    mutating func recordSuccess(_ output: WaybarWidgetOutput) {
        self.output = output
        self.consecutiveFailures = 0
        self.lastError = nil
    }

    mutating func recordFailure(_ message: String) {
        self.consecutiveFailures += 1
        self.lastError = message
    }

    var displayOutput: WaybarWidgetOutput {
        if consecutiveFailures >= 3 {
            return WaybarWidgetOutput(
                text: "…",
                tooltip: lastError ?? "Widget failed",
                tone: .err,
                percentage: nil,
                rawClass: "err"
            )
        }
        if consecutiveFailures > 0 || output == nil {
            return WaybarWidgetOutput(
                text: "…",
                tooltip: lastError,
                tone: .muted,
                percentage: nil,
                rawClass: nil
            )
        }
        return output!
    }
}

enum WaybarWidgetParser {
    static func parse(stdout: String, definition: WaybarWidgetDefinition) -> WaybarWidgetOutput? {
        if definition.expectsJSON {
            return parseJSON(stdout: stdout, format: definition.format)
        }
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // A bar-layout command module prints either plain text or Waybar JSON.
        if definition.returnType == BarCommandModule.autoReturnType,
           trimmed.split(whereSeparator: \.isNewline).last?.trimmingCharacters(in: .whitespaces).hasPrefix("{") == true,
           let json = parseJSON(stdout: trimmed, format: definition.format) {
            return json
        }
        let formatted = applyFormat(definition.format, to: trimmed)
        return WaybarWidgetOutput(text: formatted, tooltip: nil, tone: .fg, percentage: nil, rawClass: nil)
    }

    static func parseJSON(stdout: String, format: String? = nil) -> WaybarWidgetOutput? {
        let lines = stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let lastLine = lines.last,
              let data = lastLine.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let rawText: String
        if let text = object["text"] as? String {
            rawText = text
        } else if let num = object["text"] as? NSNumber {
            rawText = num.stringValue
        } else {
            return nil
        }

        let formatted = applyFormat(format, to: rawText)
        let tooltip = (object["tooltip"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        var rawClass: String?
        let tone: WaybarWidgetTone
        if let classString = object["class"] as? String {
            rawClass = classString
            tone = WaybarWidgetTone.from(waybarClass: classString)
        } else if let classArray = object["class"] as? [String] {
            rawClass = classArray.joined(separator: " ")
            tone = WaybarWidgetTone.from(classes: classArray)
        } else {
            tone = .fg
        }

        let percentage: Int?
        if let pct = object["percentage"] as? Int {
            percentage = max(0, min(100, pct))
        } else if let pct = object["percentage"] as? Double {
            percentage = max(0, min(100, Int(pct.rounded())))
        } else {
            percentage = nil
        }

        return WaybarWidgetOutput(
            text: formatted,
            tooltip: tooltip,
            tone: tone,
            percentage: percentage,
            rawClass: rawClass
        )
    }

    private static func applyFormat(_ format: String?, to text: String) -> String {
        guard let format, !format.isEmpty else { return text }
        if format.contains("{}") {
            return format.replacingOccurrences(of: "{}", with: text)
        }
        return format
    }
}

enum WaybarConfigImporter {
    enum ImportError: LocalizedError, Equatable {
        case invalidJSON

        var errorDescription: String? {
            switch self {
            case .invalidJSON: return "Invalid Waybar config.jsonc"
            }
        }
    }

    static let defaultRemotePath = "~/.config/waybar/config.jsonc"

    static func parseCustomModules(from jsonc: String, hostAlias: String? = nil) throws -> [WaybarWidgetDefinition] {
        let stripped = JSONC.stripComments(jsonc)
        guard let data = stripped.data(using: .utf8) else { throw ImportError.invalidJSON }
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ImportError.invalidJSON
        }

        let bars: [[String: Any]]
        if let dict = root as? [String: Any] {
            bars = [dict]
        } else if let array = root as? [[String: Any]] {
            bars = array
        } else {
            throw ImportError.invalidJSON
        }

        var result: [WaybarWidgetDefinition] = []
        var seen = Set<String>()

        for bar in bars {
            let zones = ["modules-left", "modules-center", "modules-right"]
            let orderedNames = zones.flatMap { bar[$0] as? [String] ?? [] }
            for moduleName in orderedNames {
                guard moduleName.hasPrefix("custom/") else { continue }
                let normalizedKey = moduleName.lowercased()
                guard seen.insert(normalizedKey).inserted else { continue }
                guard let spec = bar[moduleName] as? [String: Any],
                      let exec = (spec["exec"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !exec.isEmpty else {
                    continue
                }
                let interval: Int?
                if let intVal = spec["interval"] as? Int {
                    interval = intVal
                } else if let doubleVal = spec["interval"] as? Double {
                    interval = Int(doubleVal.rounded())
                } else {
                    interval = nil
                }

                let def = WaybarWidgetDefinition(
                    name: String(moduleName.dropFirst("custom/".count)),
                    exec: exec,
                    returnType: spec["return-type"] as? String,
                    interval: interval,
                    onClick: spec["on-click"] as? String,
                    onClickRight: spec["on-click-right"] as? String,
                    format: spec["format"] as? String,
                    host: hostAlias
                )
                result.append(def)
            }
        }

        return result
    }
}

enum WaybarWidgetRegistry {
    /// Merges local definitions over imported ones. Local wins on the same widget name.
    static func merge(local: [WaybarWidgetDefinition], imported: [WaybarWidgetDefinition]) -> [WaybarWidgetDefinition] {
        var localByKey: [String: WaybarWidgetDefinition] = [:]
        var localOrder: [String] = []
        for item in local {
            let key = item.canonicalName.lowercased()
            if localByKey[key] == nil { localOrder.append(key) }
            localByKey[key] = item
        }

        var merged: [WaybarWidgetDefinition] = []
        var consumedLocal = Set<String>()

        for item in imported {
            let key = item.canonicalName.lowercased()
            if let override = localByKey[key] {
                merged.append(override)
                consumedLocal.insert(key)
            } else {
                merged.append(item)
            }
        }

        for key in localOrder where !consumedLocal.contains(key) {
            if let item = localByKey[key] {
                merged.append(item)
            }
        }

        return merged
    }
}

/// Built-in default host stats pill (Section 13.1).
enum HostTelemetry {
    static let widgetID = "builtin/telemetry"
    static let clickCommand = "btop"
    static let intervalSeconds = 5

    /// Single POSIX-sh probe reading /proc/stat, /proc/meminfo, and GPU busy % if available.
    static let probeScript: String = #"""
sh -c '
read _ u1 n1 s1 i1 w1 q1 sq1 st1 _ < /proc/stat
sleep 0.2 2>/dev/null || sleep 1
read _ u2 n2 s2 i2 w2 q2 sq2 st2 _ < /proc/stat
idle1=$((i1 + w1)); idle2=$((i2 + w2))
tot1=$((u1 + n1 + s1 + i1 + w1 + q1 + sq1 + st1))
tot2=$((u2 + n2 + s2 + i2 + w2 + q2 + sq2 + st2))
dt=$((tot2 - tot1)); di=$((idle2 - idle1))
if [ "$dt" -gt 0 ]; then cpu=$(((dt - di) * 100 / dt)); else cpu=0; fi
mt=0; ma=0; mf=0; mb=0; mc=0
while read -r k v _; do
  case "$k" in
    MemTotal:) mt=$v ;;
    MemAvailable:) ma=$v ;;
    MemFree:) mf=$v ;;
    Buffers:) mb=$v ;;
    Cached:) mc=$v ;;
  esac
done < /proc/meminfo
if [ "$ma" -gt 0 ]; then used=$((mt - ma)); else used=$((mt - mf - mb - mc)); fi
[ "$used" -lt 0 ] && used=0
gpu="none"
if command -v nvidia-smi >/dev/null 2>&1; then
  g=$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits 2>/dev/null | head -n 1 | tr -dc "0-9")
  [ -n "$g" ] && gpu="$g"
elif command -v rocm-smi >/dev/null 2>&1; then
  g=$(rocm-smi --showuse 2>/dev/null | awk "/GPU use/{gsub(/[^0-9]/,\"\",\$NF); print \$NF; exit}")
  [ -n "$g" ] && gpu="$g"
else
  for f in /sys/class/drm/card*/device/gpu_busy_percent; do
    if [ -r "$f" ]; then
      g=$(tr -dc "0-9" < "$f" 2>/dev/null)
      if [ -n "$g" ]; then gpu="$g"; break; fi
    fi
  done
fi
printf "cpu=%s mem_used_kb=%s mem_total_kb=%s gpu=%s\n" "$cpu" "$used" "$mt" "$gpu"
'
"""#

    struct Sample: Equatable {
        var cpuPercent: Int
        var memUsedKB: UInt64
        var memTotalKB: UInt64
        var gpuPercent: Int?

        var ramPercent: Int {
            guard memTotalKB > 0 else { return 0 }
            return max(0, min(100, Int((Double(memUsedKB) / Double(memTotalKB) * 100.0).rounded())))
        }

        var maxMetric: Int {
            max(cpuPercent, ramPercent, gpuPercent ?? 0)
        }

        var tone: WaybarWidgetTone {
            if maxMetric >= 95 { return .err }
            if maxMetric >= 80 { return .warn }
            return .fg
        }

        var formattedPillText: String {
            var parts = ["CPU \(cpuPercent)%", "RAM \(Self.formatKB(memUsedKB))"]
            if let gpuPercent {
                parts.append("GPU \(gpuPercent)%")
            }
            return parts.joined(separator: " · ")
        }

        var formattedTooltip: String {
            var parts = [
                "CPU \(cpuPercent)%",
                "RAM \(Self.formatKB(memUsedKB)) / \(Self.formatKB(memTotalKB)) (\(ramPercent)%)"
            ]
            if let gpuPercent {
                parts.append("GPU \(gpuPercent)%")
            }
            return parts.joined(separator: " · ") + "\nClick: btop"
        }

        static func formatKB(_ kb: UInt64) -> String {
            let gib = Double(kb) / (1024.0 * 1024.0)
            if gib >= 1.0 {
                return String(format: "%.1fG", gib)
            }
            let mib = Double(kb) / 1024.0
            return String(format: "%.0fM", max(0, mib))
        }
    }

    static func parseSample(_ stdout: String) -> Sample? {
        let lines = stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let line = lines.last else { return nil }

        var pairs: [String: String] = [:]
        for token in line.split(whereSeparator: \.isWhitespace) {
            let kv = token.split(separator: "=", maxSplits: 1)
            if kv.count == 2 {
                pairs[String(kv[0])] = String(kv[1])
            }
        }

        guard let cpuRaw = pairs["cpu"].flatMap(Int.init),
              let usedRaw = pairs["mem_used_kb"].flatMap(UInt64.init),
              let totalRaw = pairs["mem_total_kb"].flatMap(UInt64.init),
              totalRaw > 0 else {
            return nil
        }

        let cpu = max(0, min(100, cpuRaw))
        let gpu: Int?
        if let rawGPU = pairs["gpu"], rawGPU != "none", let value = Int(rawGPU) {
            gpu = max(0, min(100, value))
        } else {
            gpu = nil
        }

        return Sample(cpuPercent: cpu, memUsedKB: usedRaw, memTotalKB: totalRaw, gpuPercent: gpu)
    }

    static func parseOutput(_ stdout: String) -> WaybarWidgetOutput? {
        guard let sample = parseSample(stdout) else { return nil }
        return WaybarWidgetOutput(
            text: sample.formattedPillText,
            tooltip: sample.formattedTooltip,
            tone: sample.tone,
            percentage: sample.maxMetric,
            rawClass: sample.tone == .err ? "err" : (sample.tone == .warn ? "warn" : nil)
        )
    }
}
