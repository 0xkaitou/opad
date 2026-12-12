import Foundation

// MARK: - Codex JSONL Stream Event Models (Pure Foundation, 100% MIT)

enum CodexItemStatus: String, Equatable, Codable, Sendable {
    case inProgress = "in_progress"
    case completed
    case failed
    case interrupted
    case unknown

    init(raw: String?) {
        switch raw?.lowercased() {
        case "in_progress", "running", "pending": self = .inProgress
        case "completed", "done", "succeeded": self = .completed
        case "failed", "error": self = .failed
        case "interrupted", "cancelled", "canceled": self = .interrupted
        default: self = .unknown
        }
    }
}

struct CodexTurnUsage: Equatable, Sendable {
    var inputTokens: Int
    var cachedInputTokens: Int
    var outputTokens: Int
}

enum CodexStreamItem: Equatable, Sendable {
    case agentMessage(id: String, text: String)
    case reasoning(id: String, text: String)
    case commandExecution(id: String, command: String, output: String, exitCode: Int?, status: CodexItemStatus)
    case fileChange(id: String, summary: String, status: CodexItemStatus)
    case other(id: String, kind: String)
}

enum CodexEvent: Equatable, Sendable {
    case threadStarted(threadId: String)
    case turnStarted
    case itemStarted(CodexStreamItem)
    case itemUpdated(CodexStreamItem)
    case itemCompleted(CodexStreamItem)
    case turnCompleted(usage: CodexTurnUsage?)
    case turnFailed(message: String)
    case error(message: String)
    case ignored
}

/// Incremental UTF-8 JSONL parser for `codex exec --json` and `codex exec resume --json`.
/// Handles arbitrary chunk boundaries, `\r\n`, non-JSON stderr/chatter, and unknown event schemas safely.
struct CodexEventParser: Sendable {
    private var buffer = Data()

    mutating func append(_ chunk: Data) -> [CodexEvent] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var events: [CodexEvent] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[..<nl]
            buffer.removeSubrange(...nl)
            if let line = String(data: Data(lineData), encoding: .utf8) {
                let ev = Self.parseLine(line)
                if ev != .ignored {
                    events.append(ev)
                }
            }
        }
        return events
    }

    mutating func finish() -> [CodexEvent] {
        guard !buffer.isEmpty else { return [] }
        let rem = buffer
        buffer.removeAll(keepingCapacity: false)
        guard let line = String(data: rem, encoding: .utf8) else { return [] }
        let ev = Self.parseLine(line)
        return ev == .ignored ? [] : [ev]
    }

    static func parseLine(_ rawLine: String) -> CodexEvent {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "{", let data = trimmed.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else {
            return .ignored
        }

        switch type {
        case "thread.started":
            if let tid = obj["thread_id"] as? String, !tid.isEmpty {
                return .threadStarted(threadId: tid)
            }
            return .ignored

        case "turn.started":
            return .turnStarted

        case "item.started":
            guard let itemDict = obj["item"] as? [String: Any],
                  let item = parseItem(itemDict) else { return .ignored }
            return .itemStarted(item)

        case "item.updated":
            guard let itemDict = obj["item"] as? [String: Any],
                  let item = parseItem(itemDict) else { return .ignored }
            return .itemUpdated(item)

        case "item.completed":
            guard let itemDict = obj["item"] as? [String: Any],
                  let item = parseItem(itemDict) else { return .ignored }
            return .itemCompleted(item)

        case "turn.completed":
            let usage: CodexTurnUsage?
            if let u = obj["usage"] as? [String: Any] {
                usage = CodexTurnUsage(
                    inputTokens: (u["input_tokens"] as? NSNumber)?.intValue ?? 0,
                    cachedInputTokens: (u["cached_input_tokens"] as? NSNumber)?.intValue ?? 0,
                    outputTokens: (u["output_tokens"] as? NSNumber)?.intValue ?? 0
                )
            } else {
                usage = nil
            }
            return .turnCompleted(usage: usage)

        case "turn.failed":
            let msg = (obj["error"] as? [String: Any])?["message"] as? String
                ?? (obj["message"] as? String)
                ?? "Turn failed"
            return .turnFailed(message: msg)

        case "error":
            let msg = (obj["message"] as? String)
                ?? (obj["error"] as? [String: Any])?["message"] as? String
                ?? "Unknown error"
            return .error(message: msg)

        default:
            return .ignored
        }
    }

    private static func parseItem(_ dict: [String: Any]) -> CodexStreamItem? {
        guard let itemType = dict["type"] as? String else { return nil }
        let id = (dict["id"] as? String) ?? UUID().uuidString

        switch itemType {
        case "agent_message", "assistant_message", "message":
            let text = extractText(from: dict)
            return .agentMessage(id: id, text: text)

        case "reasoning":
            let text = extractText(from: dict)
            return .reasoning(id: id, text: text)

        case "command_execution":
            let rawCmd = (dict["command"] as? String) ?? ""
            let output = (dict["aggregated_output"] as? String) ?? (dict["output"] as? String) ?? ""
            let exitCode = (dict["exit_code"] as? NSNumber)?.intValue
            let status = CodexItemStatus(raw: dict["status"] as? String)
            return .commandExecution(
                id: id,
                command: cleanShellCommand(rawCmd),
                output: output,
                exitCode: exitCode,
                status: status
            )

        case "file_change":
            let status = CodexItemStatus(raw: dict["status"] as? String)
            var paths: [String] = []
            if let changes = dict["changes"] as? [[String: Any]] {
                for c in changes {
                    if let p = c["path"] as? String, !p.isEmpty {
                        let kind = (c["kind"] as? String) ?? "edit"
                        paths.append("\(kind) \(p)")
                    }
                }
            }
            let summary = paths.isEmpty ? "Updated files" : paths.joined(separator: ", ")
            return .fileChange(id: id, summary: summary, status: status)

        default:
            return .other(id: id, kind: itemType)
        }
    }

    private static func extractText(from dict: [String: Any]) -> String {
        if let text = dict["text"] as? String {
            return text
        }
        if let delta = dict["delta"] as? String {
            return delta
        }
        if let content = dict["content"] as? [[String: Any]] {
            let parts = content.compactMap { $0["text"] as? String }
            if !parts.isEmpty { return parts.joined() }
        }
        return ""
    }

    /// Collapses control characters, CRLF/LF/CR/TAB, and runs of whitespace into a clean single-line summary.
    static func sanitizeSingleLine(_ raw: String) -> String {
        var cleaned = String.UnicodeScalarView()
        cleaned.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                cleaned.append(" ")
            } else {
                cleaned.append(scalar)
            }
        }
        return String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Strips outer `/bin/bash -lc '...'` or `/bin/sh -lc '...'` shell wrapper and sanitizes newlines/control chars
    /// into a crisp single-line `$ <cmd>` summary.
    static func cleanShellCommand(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["/bin/bash -lc ", "/bin/sh -lc ", "bash -lc ", "sh -lc ", "/bin/bash -c ", "/bin/sh -c "] {
            if s.hasPrefix(prefix) {
                var inner = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if inner.count >= 2 && ((inner.first == "'" && inner.last == "'") || (inner.first == "\"" && inner.last == "\"")) {
                    inner = String(inner.dropFirst().dropLast())
                }
                return sanitizeSingleLine(inner)
            }
        }
        return sanitizeSingleLine(s)
    }
}

// MARK: - Device Auth Output Parser

struct CodexDeviceAuthState: Equatable, Sendable {
    var verificationURL: String?
    var userCode: String?
    var loggedIn: Bool = false
}

enum CodexDeviceAuthParser {
    static let defaultVerificationURL = "https://auth.openai.com/codex/device"

    static func stripANSI(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\x1B\\[[0-9;?]*[ -/]*[@-~]") else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    static func parse(_ rawOutput: String) -> CodexDeviceAuthState {
        let clean = stripANSI(rawOutput)
        var state = CodexDeviceAuthState()

        if clean.localizedCaseInsensitiveContains("successfully logged in") ||
           clean.localizedCaseInsensitiveContains("logged in using chatgpt") {
            state.loggedIn = true
        }

        if let urlRegex = try? NSRegularExpression(pattern: #"https://[^\s"'<>]+"#) {
            let nsRange = NSRange(clean.startIndex..<clean.endIndex, in: clean)
            let matches = urlRegex.matches(in: clean, range: nsRange)
            for m in matches {
                if let r = Range(m.range, in: clean) {
                    var candidate = String(clean[r])
                    while let last = candidate.last, ".,);:]".contains(last) {
                        candidate.removeLast()
                    }
                    if candidate.contains("/device") || candidate.contains("openai.com") {
                        state.verificationURL = candidate
                        break
                    }
                    if state.verificationURL == nil {
                        state.verificationURL = candidate
                    }
                }
            }
        }

        // OpenAI device codes are 4-5 uppercase alphanumerics, hyphen, 4-5 uppercase alphanumerics (e.g. ABCD-12345).
        if let codeRegex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9-])([A-Z0-9]{4,5}-[A-Z0-9]{4,5})(?![A-Za-z0-9-])"#) {
            let nsRange = NSRange(clean.startIndex..<clean.endIndex, in: clean)
            let matches = codeRegex.matches(in: clean, range: nsRange)
            for m in matches {
                if let r = Range(m.range(at: 1), in: clean) {
                    let token = String(clean[r])
                    // Skip year-month/hex UUID prefixes by preferring tokens with at least one letter or standard 4-5 format
                    if token.rangeOfCharacter(from: .letters) != nil {
                        state.userCode = token
                        break
                    }
                }
            }
        }

        return state
    }
}

// MARK: - Chat UI Models

struct CodexToolCall: Identifiable, Equatable, Sendable {
    var id: String
    var command: String
    var output: String
    var exitCode: Int?
    var status: CodexItemStatus
    var isFileChange: Bool = false

    var isRunning: Bool { status == .inProgress }
    var succeeded: Bool {
        if let exitCode { return exitCode == 0 }
        return status == .completed
    }
}

struct CodexTileMessage: Identifiable, Equatable, Sendable {
    enum Role: String, Equatable, Sendable {
        case user
        case assistant
        case system
    }

    var id: UUID = UUID()
    var role: Role
    var text: String
    var reasoning: String = ""
    var toolCalls: [CodexToolCall] = []
    var isStreaming: Bool = false
    var errorText: String? = nil
    var workedSeconds: Int? = nil
    var timestamp: Date = Date()
}

enum CodexSessionState: Equatable, Sendable {
    case needsDownload
    case booting
    case needsAuth(url: String?, code: String?, running: Bool)
    case ready
    case running(startedAt: Date)
    case error(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

// MARK: - Dynamic Model Catalog & Reasoning Effort (Pure Foundation)

struct CodexModelOption: Equatable, Codable, Sendable {
    var slug: String
    var displayName: String
    var description: String
    var priority: Int
    var defaultEffort: String?
    var supportedEfforts: [String]
}

struct CodexModelCatalog: Equatable, Sendable {
    enum Source: String, Equatable, Codable, Sendable {
        case accountCache = "account"
        case directCatalog = "builtin"
        case fallback = "fallback"

        var badgeLabel: String {
            switch self {
            case .accountCache: return "account"
            case .directCatalog: return "built-in"
            case .fallback: return "presets"
            }
        }
    }

    var source: Source
    var models: [CodexModelOption]

    static let fallbackEfforts = ["low", "medium", "high", "xhigh"]

    static let fallback = CodexModelCatalog(
        source: .fallback,
        models: [
            CodexModelOption(slug: "gpt-6.3-astra", displayName: "GPT-6.3-Astra", description: "Our most capable and intuitive model.", priority: 0, defaultEffort: "low", supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"]),
            CodexModelOption(slug: "gpt-6-astra", displayName: "GPT-6-Astra", description: "Default ChatGPT OAuth coding model", priority: 1, defaultEffort: "low", supportedEfforts: ["low", "medium", "high", "xhigh", "max", "ultra"]),
            CodexModelOption(slug: "gpt-5.4", displayName: "GPT-5.4", description: "General purpose coding model", priority: 2, defaultEffort: "medium", supportedEfforts: fallbackEfforts),
            CodexModelOption(slug: "gpt-5.3-codex", displayName: "GPT-5.3-Codex", description: "Codex-tuned coding model", priority: 3, defaultEffort: "medium", supportedEfforts: fallbackEfforts),
            CodexModelOption(slug: "gpt-5.2-codex", displayName: "GPT-5.2-Codex", description: "Legacy Codex model", priority: 4, defaultEffort: "medium", supportedEfforts: fallbackEfforts),
        ]
    )

    func option(for slug: String) -> CodexModelOption? {
        let lower = slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return models.first(where: { $0.slug.lowercased() == lower })
    }

    /// Resolves the safe default model slug:
    /// - On baked/fallback catalogs (no `models_cache.json`), NEVER auto-selects API-only `gpt-6.2-sol`; stays on `gpt-6-astra` unless user explicitly saved another slug.
    /// - On account-entitled `models_cache.json`, honors a saved preference present in the catalog, else prefers `gpt-6-astra` if listed, else top-priority entitled model.
    func defaultModelSlug(savedPreference: String?) -> String {
        let saved = savedPreference?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if source == .accountCache {
            if !saved.isEmpty, let match = option(for: saved) {
                return match.slug
            }
            if let astra = option(for: CodexCommandBuilder.defaultModel) {
                return astra.slug
            }
            return models.first?.slug ?? CodexCommandBuilder.defaultModel
        }
        if !saved.isEmpty {
            return saved
        }
        return CodexCommandBuilder.defaultModel
    }

    /// Clamps an effort level to the model's supported reasoning levels (or returns nil when unset).
    func clampedEffort(_ raw: String?, for slug: String) -> String? {
        guard let normalized = CodexCommandBuilder.sanitizedEffort(raw) else { return nil }
        guard let opt = option(for: slug), !opt.supportedEfforts.isEmpty else {
            return normalized
        }
        if let exact = opt.supportedEfforts.first(where: { $0.lowercased() == normalized }) {
            return exact
        }
        return opt.defaultEffort ?? opt.supportedEfforts.first
    }
}

enum CodexCatalogParser {
    /// Parses compact `listModelsCommand()` output OR raw `models_cache.json` / `models-direct.json` payloads,
    /// filtering strictly to `visibility == "list"` (or omitted on pre-filtered entries) and sorting by `(priority, slug)`.
    static func parse(_ data: Data, defaultSource: CodexModelCatalog.Source = .directCatalog) -> CodexModelCatalog? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawModels = obj["models"] as? [[String: Any]] else {
            return nil
        }
        let source: CodexModelCatalog.Source = (obj["source"] as? String).flatMap(CodexModelCatalog.Source.init(rawValue:)) ?? defaultSource
        var parsed: [CodexModelOption] = []
        var seen = Set<String>()

        for entry in rawModels {
            guard let rawSlug = entry["slug"] as? String else { continue }
            let slug = rawSlug.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !slug.isEmpty else { continue }
            if let vis = entry["visibility"] as? String, vis.lowercased() != "list" {
                continue
            }
            let key = slug.lowercased()
            guard seen.insert(key).inserted else { continue }

            let displayName = (entry["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = (entry["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let priority = (entry["priority"] as? NSNumber)?.intValue ?? 999
            let defaultEffort = CodexCommandBuilder.sanitizedEffort(
                (entry["default_reasoning_level"] as? String) ?? (entry["default_effort"] as? String)
            )
            var efforts: [String] = []
            if let objs = entry["supported_reasoning_levels"] as? [[String: Any]] {
                for item in objs {
                    if let eff = CodexCommandBuilder.sanitizedEffort(item["effort"] as? String), !efforts.contains(eff) {
                        efforts.append(eff)
                    }
                }
            } else if let strs = entry["supported_reasoning_levels"] as? [String] {
                for s in strs {
                    if let eff = CodexCommandBuilder.sanitizedEffort(s), !efforts.contains(eff) {
                        efforts.append(eff)
                    }
                }
            } else if let strs = entry["supported_efforts"] as? [String] {
                for s in strs {
                    if let eff = CodexCommandBuilder.sanitizedEffort(s), !efforts.contains(eff) {
                        efforts.append(eff)
                    }
                }
            }
            parsed.append(CodexModelOption(
                slug: slug,
                displayName: (displayName?.isEmpty == false) ? displayName! : CodexPathFormatter.displayModel(slug),
                description: desc,
                priority: priority,
                defaultEffort: defaultEffort,
                supportedEfforts: efforts
            ))
        }

        guard !parsed.isEmpty else { return nil }
        parsed.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.slug.localizedCaseInsensitiveCompare(rhs.slug) == .orderedAscending
        }
        return CodexModelCatalog(source: source, models: parsed)
    }
}

// MARK: - Shell Command Builder (Pure Foundation)

enum CodexCommandBuilder {
    static let authFilePath = "/root/.codex/auth.json"
    static let directCatalogPath = "/root/.codex/models-direct.json"
    static let accountCachePath = "/root/.codex/models_cache.json"
    static let modelPreferenceKey = "opad.codex.model"
    static let effortPreferenceKey = "opad.codex.effort"
    /// Verified default model for ChatGPT OAuth accounts (never silently falls back to API-only catalog entry #0).
    static let defaultModel = "gpt-6-astra"
    static let modelPresets = ["gpt-6.3-astra", "gpt-6-astra", "gpt-5.4", "gpt-5.3-codex", "gpt-5.2-codex"]

    static func resolvedModel(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? defaultModel : trimmed
    }

    static func sanitizedEffort(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, clean != "default", clean != "auto", clean != "off", clean != "none" else { return nil }
        guard clean.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        return clean
    }

    /// Bulletproof POSIX single-quote escaping (`'` -> `'\''`).
    static func shellSingleQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static var authCheckCommand: String {
        "if [ -s \(authFilePath) ]; then echo OPAD_CODEX_AUTH=OK; else echo OPAD_CODEX_AUTH=NONE; fi"
    }

    static var deviceAuthCommand: String {
        "exec /usr/local/bin/codex login --device-auth"
    }

    /// Emits a compact JSON catalog of all `visibility == "list"` models sorted by `priority`,
    /// preferring account-entitled `/root/.codex/models_cache.json`, else `/root/.codex/models-direct.json`,
    /// else `codex debug models`.
    static func listModelsCommand() -> String {
        let py = #"""
import json, os, subprocess, sys
home = os.environ.get("CODEX_HOME") or "/root/.codex"
cache_p = os.path.join(home, "models_cache.json")
direct_p = os.path.join(home, "models-direct.json")
has_account = False
if os.path.isfile(cache_p) and os.path.getsize(cache_p) > 0:
    try:
        ac = json.load(open(cache_p, "r", encoding="utf-8"))
        has_account = isinstance(ac, dict) and isinstance(ac.get("models"), list) and len(ac["models"]) > 0
    except Exception:
        has_account = False
src = "account" if has_account else "builtin"
data = None
for path in (direct_p, cache_p):
    if os.path.isfile(path) and os.path.getsize(path) > 0:
        try:
            cand = json.load(open(path, "r", encoding="utf-8"))
            if isinstance(cand, dict) and isinstance(cand.get("models"), list) and len(cand["models"]) > 0:
                data = cand
                break
        except Exception:
            pass
if data is None and os.path.isfile("/usr/local/bin/codex"):
    try:
        raw = subprocess.check_output(["/usr/local/bin/codex", "debug", "models"], text=True, stderr=subprocess.DEVNULL)
        idx = raw.find("{")
        if idx >= 0:
            data = json.loads(raw[idx:])
            src = "builtin"
    except Exception:
        data = None
models = []
if isinstance(data, dict):
    for m in data.get("models") or []:
        if not isinstance(m, dict):
            continue
        slug = (m.get("slug") or "").strip()
        if not slug:
            continue
        vis = str(m.get("visibility") or "list").lower()
        if vis != "list":
            continue
        efforts = []
        for item in m.get("supported_reasoning_levels") or []:
            if isinstance(item, dict) and item.get("effort"):
                efforts.append(str(item["effort"]))
            elif isinstance(item, str) and item:
                efforts.append(item)
        models.append({
            "slug": slug,
            "display_name": m.get("display_name") or slug,
            "description": m.get("description") or "",
            "priority": m.get("priority") if isinstance(m.get("priority"), int) else 999,
            "visibility": "list",
            "default_reasoning_level": m.get("default_reasoning_level"),
            "supported_reasoning_levels": efforts,
        })
models.sort(key=lambda x: (x["priority"], x["slug"].lower()))
print(json.dumps({"source": src, "models": models}, separators=(",", ":")))
"""#
        let b64 = Data(py.utf8).base64EncodedString()
        return "export CODEX_HOME=/root/.codex; [ -r /etc/profile.d/opad-codex.sh ] && . /etc/profile.d/opad-codex.sh; type _opad_ensure_codex_catalog >/dev/null 2>&1 && _opad_ensure_codex_catalog >/dev/null 2>&1 || true; printf '%s' '\(b64)' | base64 -d | python3 -"
    }

    /// Builds the exact non-interactive `codex exec --json` or `codex exec resume --json` command
    /// using the cached direct-tools catalog (`models-direct.json`) when `codex-code-mode-host` is absent,
    /// `approval_policy="never"`, optional `model_reasoning_effort`, and `--dangerously-bypass-approvals-and-sandbox`.
    static func turnCommand(
        prompt: String,
        threadId: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        workingDirectory: String? = nil,
        extraConfig: [String] = []
    ) -> String {
        var configParts: [String] = [
            "-c 'approval_policy=\"never\"'"
        ]
        if let effort = sanitizedEffort(reasoningEffort) {
            configParts.append("-c 'model_reasoning_effort=\"\(effort)\"'")
        }
        for override in extraConfig where !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            configParts.append("-c \(shellSingleQuote(override))")
        }
        let configFlags = configParts.joined(separator: " ")

        let effectiveModel = Self.resolvedModel(model)
        let modelFlag = " -m \(shellSingleQuote(effectiveModel))"

        let execInvocation: String
        if let tid = threadId?.trimmingCharacters(in: .whitespacesAndNewlines), !tid.isEmpty {
            execInvocation = "exec resume --json --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox\(modelFlag) \(shellSingleQuote(tid)) \(shellSingleQuote(prompt))"
        } else {
            execInvocation = "exec --json --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox\(modelFlag) -- \(shellSingleQuote(prompt))"
        }

        let cdLine: String
        if let cwd = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines), !cwd.isEmpty {
            cdLine = "cd \(shellSingleQuote(cwd)) &&\n"
        } else {
            cdLine = ""
        }

        return """
        export SHELL=/bin/bash OPAD_URL=http://10.0.2.2:8491 CODEX_HOME=/root/.codex
        \(cdLine)[ -r /etc/profile.d/opad-codex.sh ] && . /etc/profile.d/opad-codex.sh
        if type _opad_ensure_codex_catalog >/dev/null 2>&1 && _opad_ensure_codex_catalog; then
          exec /usr/local/bin/codex -c 'model_catalog_json="\(directCatalogPath)"' -c 'features.remote_models=false' \(configFlags) \(execInvocation)
        else
          exec /usr/local/bin/codex \(configFlags) \(execInvocation)
        fi
        """
    }
}


// MARK: - Terminal-Inline Codex Handoff (OSC 1337;OPadCodex=<base64-json>)

/// Parsed payload emitted by `/etc/profile.d/opad-codex.sh` when the user types `codex`
/// inside an interactive On-Device Linux terminal tile.
struct CodexInlineRequest: Equatable, Sendable {
    static let oscPrefix = "OPadCodex="
    static let defaultWorkingDirectory = "/root"

    var action: String
    var cwd: String
    var prompt: String?
    var model: String?
    var resume: Bool

    /// Parses either `"OPadCodex=<b64>"` or `"1337;OPadCodex=<b64>"`.
    /// Returns `nil` safely on malformed prefixes, invalid base64, invalid JSON, or unsupported actions.
    static func parse(oscPayload: String) -> CodexInlineRequest? {
        var trimmed = oscPayload.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("1337;") {
            trimmed = String(trimmed.dropFirst(5))
        }
        guard trimmed.hasPrefix(oscPrefix) else { return nil }
        var b64 = String(trimmed.dropFirst(oscPrefix.count))
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b64.isEmpty else { return nil }
        // Support base64url and missing padding gracefully
        b64 = b64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem != 0 {
            b64 += String(repeating: "=", count: 4 - rem)
        }
        guard let jsonData = Data(base64Encoded: b64),
              let obj = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any],
              let action = obj["action"] as? String,
              action == "open" else {
            return nil
        }

        let rawCwd = (obj["cwd"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cwd = rawCwd.isEmpty ? defaultWorkingDirectory : rawCwd
        let rawPrompt = (obj["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = (rawPrompt?.isEmpty == false) ? rawPrompt : nil
        let rawModel = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (rawModel?.isEmpty == false) ? rawModel : nil
        let resume: Bool
        if let b = obj["resume"] as? Bool {
            resume = b
        } else if let n = obj["resume"] as? NSNumber {
            resume = n.boolValue
        } else {
            resume = false
        }

        return CodexInlineRequest(
            action: action,
            cwd: cwd,
            prompt: prompt,
            model: model,
            resume: resume
        )
    }
}

/// Streaming byte-level OSC 1337 scanner that intercepts `\e]1337;OPadCodex=<b64>\a` (or ST `\e\\`)
/// across arbitrary PTY chunk boundaries, strips matched handoff sequences from terminal output, and
/// preserves all normal bytes and unrelated escape sequences intact.
struct CodexInlineOSCScanner: Sendable {
    struct ScanResult: Equatable, Sendable {
        var filteredBytes: [UInt8]
        var requests: [CodexInlineRequest]
    }

    private enum State {
        case normal
        case sawEsc
        case oscHeader
        case oscPayload
        case oscPayloadSawEsc
    }

    private static let matchPrefix: [UInt8] = Array("1337;OPadCodex=".utf8)
    private static let maxPayloadBytes = 32_768

    private var state: State = .normal
    private var headerBuf: [UInt8] = []
    private var payloadBuf: [UInt8] = []

    mutating func reset() {
        state = .normal
        headerBuf.removeAll(keepingCapacity: false)
        payloadBuf.removeAll(keepingCapacity: false)
    }

    mutating func feed(_ bytes: [UInt8]) -> ScanResult {
        guard !bytes.isEmpty else { return ScanResult(filteredBytes: [], requests: []) }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var requests: [CodexInlineRequest] = []

        for byte in bytes {
            switch state {
            case .normal:
                if byte == 0x1B {
                    state = .sawEsc
                } else {
                    out.append(byte)
                }

            case .sawEsc:
                if byte == 0x5D { // ']'
                    headerBuf.removeAll(keepingCapacity: true)
                    state = .oscHeader
                } else if byte == 0x1B {
                    out.append(0x1B)
                    // remain in .sawEsc
                } else {
                    out.append(0x1B)
                    out.append(byte)
                    state = .normal
                }

            case .oscHeader:
                let expected = Self.matchPrefix[headerBuf.count]
                if byte == expected {
                    headerBuf.append(byte)
                    if headerBuf.count == Self.matchPrefix.count {
                        payloadBuf.removeAll(keepingCapacity: true)
                        state = .oscPayload
                    }
                } else {
                    // Not our OSC prefix — emit buffered bytes untouched
                    out.append(0x1B)
                    out.append(0x5D)
                    out.append(contentsOf: headerBuf)
                    headerBuf.removeAll(keepingCapacity: true)
                    if byte == 0x1B {
                        state = .sawEsc
                    } else {
                        out.append(byte)
                        state = .normal
                    }
                }

            case .oscPayload:
                if byte == 0x07 { // BEL terminates OSC
                    finishPayload(into: &requests)
                    state = .normal
                } else if byte == 0x1B {
                    state = .oscPayloadSawEsc
                } else if payloadBuf.count < Self.maxPayloadBytes {
                    payloadBuf.append(byte)
                } else {
                    // Exceeded bound — drop malformed runaway sequence cleanly
                    payloadBuf.removeAll(keepingCapacity: false)
                    state = .normal
                }

            case .oscPayloadSawEsc:
                if byte == 0x5C { // '\' completes ST (\)
                    finishPayload(into: &requests)
                    state = .normal
                } else {
                    // Aborted OSC; reset and process this byte cleanly
                    payloadBuf.removeAll(keepingCapacity: false)
                    out.append(0x1B)
                    if byte == 0x5D {
                        headerBuf.removeAll(keepingCapacity: true)
                        state = .oscHeader
                    } else if byte == 0x1B {
                        state = .sawEsc
                    } else {
                        out.append(byte)
                        state = .normal
                    }
                }
            }
        }

        return ScanResult(filteredBytes: out, requests: requests)
    }

    private mutating func finishPayload(into requests: inout [CodexInlineRequest]) {
        let payload = "1337;OPadCodex=" + String(decoding: payloadBuf, as: UTF8.self)
        payloadBuf.removeAll(keepingCapacity: false)
        headerBuf.removeAll(keepingCapacity: false)
        if let req = CodexInlineRequest.parse(oscPayload: payload) {
            requests.append(req)
        }
    }
}

// MARK: - Slash Commands & Path Formatting (Pure Foundation)

enum CodexSlashCommand: Equatable, Sendable {
    case exit
    case newThread

    static func parse(_ raw: String) -> CodexSlashCommand? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "/exit", "/quit", "/q":
            return .exit
        case "/new", "/clear":
            return .newThread
        default:
            return nil
        }
    }
}

enum CodexPathFormatter {
    static func abbreviate(_ cwd: String) -> String {
        var clean = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.count > 1 && clean.hasSuffix("/") {
            clean.removeLast()
        }
        if clean.isEmpty || clean == "/root" {
            return "~"
        }
        if clean.hasPrefix("/root/") {
            return "~/" + clean.dropFirst("/root/".count)
        }
        if clean == "/workspace" {
            return "~/ipad"
        }
        if clean.hasPrefix("/workspace/") {
            return "~/ipad/" + clean.dropFirst("/workspace/".count)
        }
        return clean
    }

    static func displayModel(_ model: String?, catalog: [CodexModelOption] = []) -> String {
        let resolved = CodexCommandBuilder.resolvedModel(model)
        let lower = resolved.lowercased()
        if let opt = catalog.first(where: { $0.slug.lowercased() == lower }), !opt.displayName.isEmpty {
            return opt.displayName
        }
        switch lower {
        case "gpt-6.3-astra": return "GPT-6.3-Astra"
        case "gpt-6-astra": return "GPT-6-Astra"
        case "gpt-6.2-sol": return "GPT-6.2-Sol"
        case "gpt-6.2-astra": return "GPT-6.2-Astra"
        case "gpt-6.1-sol": return "GPT-6.1-Sol"
        case "gpt-6.1-terra": return "GPT-6.1 Terra"
        case "gpt-6-sol": return "GPT-6-Sol"
        case "gpt-6-luna": return "GPT-6-Luna"
        case "gpt-5.4": return "GPT-5.4"
        case "gpt-5.3-codex": return "GPT-5.3-Codex"
        case "gpt-5.2-codex": return "GPT-5.2-Codex"
        default: return resolved
        }
    }
}
