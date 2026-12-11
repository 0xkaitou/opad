import Foundation
import SwiftUI

/// Drives OPad's native 120 Hz Codex Tile over the SINGLE shared `OnDeviceLinuxController` VM (0 extra VM RAM)
/// via raw non-PTY pipes (`openPipeCommand`) so JSONL streams cleanly without TTY wrapping or ANSI corruption.
@MainActor
final class CodexTileController: ObservableObject {
    @Published private(set) var state: CodexSessionState = .booting {
        didSet {
            if state != oldValue {
                onStateChanged?(state)
            }
        }
    }
    @Published private(set) var messages: [CodexTileMessage] = []
    @Published private(set) var threadId: String? = nil
    @Published private(set) var lastUsage: CodexTurnUsage? = nil
    @Published var selectedModel: String? = nil
    @Published var selectedEffort: String? = nil
    @Published private(set) var modelCatalog: CodexModelCatalog = .fallback
    @Published var draft: String = ""

    let workingDirectory: String
    private let linux: OnDeviceLinuxController
    private let documents: URL
    private let profile: String
    private let hostsProvider: () -> [Host]
    private let customBundle: OnDeviceLinuxImageManager.ResolvedBundle?
    var extraConfigOverrides: [String] = []
    var skipAuthCheck: Bool = false
    var onExit: (() -> Void)?
    var onEvent: ((CodexEvent) -> Void)?
    var onStateChanged: ((CodexSessionState) -> Void)?
    var onTurnStopped: (() -> Void)?
    var onTurnFinishedError: ((String?) -> Void)?
    var onCatalogLoaded: ((CodexModelCatalog) -> Void)?
    private var sawTerminalTurnEvent = false
    private var turnCancelledByUser = false
    private var hasExplicitModelOverride = false
    private let defaults: UserDefaults

    private var activePipeSID: UInt32?
    private var authPipeSID: UInt32?
    private var activeAssistantMessageID: UUID?
    private var activeTurnStartedAt: Date?
    private var pendingInitialPrompt: String?
    private var eventParser = CodexEventParser()
    private var stderrBuffer = ""
    private var deviceAuthBuffer = ""
    private var hasPrepared = false

    init(
        linux: OnDeviceLinuxController,
        documents: URL,
        profile: String = OnDeviceLinux.defaultProfile,
        workingDirectory: String = CodexInlineRequest.defaultWorkingDirectory,
        initialPrompt: String? = nil,
        initialModel: String? = nil,
        hostsProvider: @escaping () -> [Host] = { [] },
        customBundle: OnDeviceLinuxImageManager.ResolvedBundle? = nil,
        defaults: UserDefaults = .standard,
        onExit: (() -> Void)? = nil
    ) {
        let cleanCwd = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        self.workingDirectory = cleanCwd.isEmpty ? CodexInlineRequest.defaultWorkingDirectory : cleanCwd
        self.linux = linux
        self.documents = documents
        self.profile = profile
        self.hostsProvider = hostsProvider
        self.customBundle = customBundle
        self.onExit = onExit
        self.defaults = defaults
        let trimmedModel = initialModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedModel, !trimmedModel.isEmpty {
            self.selectedModel = trimmedModel
            self.hasExplicitModelOverride = true
        } else if let savedModel = defaults.string(forKey: CodexCommandBuilder.modelPreferenceKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !savedModel.isEmpty {
            self.selectedModel = savedModel
        }
        if let savedEffort = CodexCommandBuilder.sanitizedEffort(defaults.string(forKey: CodexCommandBuilder.effortPreferenceKey)) {
            self.selectedEffort = savedEffort
        }
        let trimmedPrompt = initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedPrompt, !trimmedPrompt.isEmpty {
            self.pendingInitialPrompt = trimmedPrompt
        }
    }

    var isInlineMode: Bool { onExit != nil }

    func exitToShell() {
        cancel()
        if let sid = authPipeSID {
            linux.closeSession(sid)
            authPipeSID = nil
        }
        onExit?()
    }

    private func consumePendingInitialPromptIfNeeded() {
        guard state == .ready, let initial = pendingInitialPrompt else { return }
        pendingInitialPrompt = nil
        send(prompt: initial)
    }

    deinit {
        let active = activePipeSID
        let auth = authPipeSID
        let controller = linux
        Task { @MainActor in
            if let active { controller.closeSession(active) }
            if let auth { controller.closeSession(auth) }
        }
    }

    var isImageInstalled: Bool {
        if customBundle != nil { return true }
        return OnDeviceLinuxImageManager(documents: documents).hasInstalledOrStagedBundle(profile: profile)
    }

    func prepare(force: Bool = false) {
        if hasPrepared && !force && state != .needsDownload { return }
        hasPrepared = true

        guard isImageInstalled else {
            state = .needsDownload
            return
        }

        if skipAuthCheck {
            state = .ready
            fetchModelCatalog()
            consumePendingInitialPromptIfNeeded()
            return
        }

        state = .booting
        checkAuthStatus()
    }

    func checkAuthStatus() {
        guard isImageInstalled else {
            state = .needsDownload
            return
        }
        if let sid = authPipeSID {
            linux.closeSession(sid)
            authPipeSID = nil
        }

        var output = ""
        do {
            let sid = try linux.openPipeCommand(
                profile: profile,
                documents: documents,
                command: CodexCommandBuilder.authCheckCommand,
                cwd: "/root",
                hosts: hostsProvider(),
                customBundle: customBundle,
                onStdout: { bytes in
                    output += String(decoding: bytes, as: UTF8.self)
                },
                onStderr: { _ in },
                onExit: { [weak self] code, err in
                    guard let self else { return }
                    self.authPipeSID = nil
                    if let err, !err.isEmpty {
                        self.state = .error(err)
                        return
                    }
                    if output.contains("OPAD_CODEX_AUTH=OK") {
                        self.state = .ready
                        self.fetchModelCatalog()
                        self.consumePendingInitialPromptIfNeeded()
                    } else if code == 0 || output.contains("OPAD_CODEX_AUTH=NONE") {
                        self.state = .needsAuth(url: nil, code: nil, running: false)
                    } else {
                        self.state = .error("Could not verify Codex sign-in (exit \(code)).")
                    }
                }
            )
            authPipeSID = sid
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    func startDeviceAuth() {
        guard isImageInstalled else {
            state = .needsDownload
            return
        }
        cancelDeviceAuth()
        deviceAuthBuffer = ""
        state = .needsAuth(url: CodexDeviceAuthParser.defaultVerificationURL, code: nil, running: true)

        do {
            let sid = try linux.openPipeCommand(
                profile: profile,
                documents: documents,
                command: CodexCommandBuilder.deviceAuthCommand,
                cwd: "/root",
                hosts: hostsProvider(),
                customBundle: customBundle,
                onStdout: { [weak self] bytes in
                    self?.consumeDeviceAuthBytes(bytes)
                },
                onStderr: { [weak self] bytes in
                    self?.consumeDeviceAuthBytes(bytes)
                },
                onExit: { [weak self] code, err in
                    guard let self else { return }
                    self.authPipeSID = nil
                    let parsed = CodexDeviceAuthParser.parse(self.deviceAuthBuffer)
                    if parsed.loggedIn || code == 0 {
                        self.state = .ready
                    } else if let err, !err.isEmpty {
                        self.state = .error(err)
                    } else {
                        self.state = .needsAuth(
                            url: parsed.verificationURL ?? CodexDeviceAuthParser.defaultVerificationURL,
                            code: parsed.userCode,
                            running: false
                        )
                    }
                }
            )
            authPipeSID = sid
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    func cancelDeviceAuth() {
        if let sid = authPipeSID {
            linux.closeSession(sid)
            authPipeSID = nil
        }
    }

    private func consumeDeviceAuthBytes(_ bytes: [UInt8]) {
        deviceAuthBuffer += String(decoding: bytes, as: UTF8.self)
        let parsed = CodexDeviceAuthParser.parse(deviceAuthBuffer)
        if parsed.loggedIn {
            state = .ready
            consumePendingInitialPromptIfNeeded()
            return
        }
        state = .needsAuth(
            url: parsed.verificationURL ?? CodexDeviceAuthParser.defaultVerificationURL,
            code: parsed.userCode,
            running: true
        )
    }

    func sendDraft() {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        draft = ""
        send(prompt: prompt)
    }

    func send(prompt rawPrompt: String) {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }

        if let slash = CodexSlashCommand.parse(prompt) {
            switch slash {
            case .exit:
                exitToShell()
            case .newThread:
                newThread()
            }
            return
        }

        guard !state.isRunning else { return }
        guard isImageInstalled else {
            state = .needsDownload
            return
        }

        messages.append(CodexTileMessage(role: .user, text: prompt))
        let assistantMsg = CodexTileMessage(role: .assistant, text: "", isStreaming: true)
        messages.append(assistantMsg)
        activeAssistantMessageID = assistantMsg.id
        eventParser = CodexEventParser()
        stderrBuffer = ""
        sawTerminalTurnEvent = false
        turnCancelledByUser = false
        let startedAt = Date()
        activeTurnStartedAt = startedAt
        state = .running(startedAt: startedAt)

        let cmd = CodexCommandBuilder.turnCommand(
            prompt: prompt,
            threadId: threadId,
            model: selectedModel,
            reasoningEffort: selectedEffort,
            workingDirectory: workingDirectory,
            extraConfig: extraConfigOverrides
        )

        do {
            let sid = try linux.openPipeCommand(
                profile: profile,
                documents: documents,
                command: cmd,
                cwd: workingDirectory,
                hosts: hostsProvider(),
                customBundle: customBundle,
                onStdout: { [weak self] bytes in
                    self?.consumeStreamStdout(bytes)
                },
                onStderr: { [weak self] bytes in
                    self?.consumeStreamStderr(bytes)
                },
                onExit: { [weak self] code, err in
                    self?.handleTurnExit(code: code, runtimeError: err)
                }
            )
            activePipeSID = sid
        } catch {
            finishActiveAssistant(error: error.localizedDescription)
            onTurnFinishedError?(error.localizedDescription)
            state = .ready
        }
    }

    func cancel() {
        guard let sid = activePipeSID else { return }
        turnCancelledByUser = true
        activePipeSID = nil
        linux.closeSession(sid)
        if let msgID = activeAssistantMessageID,
           let idx = messages.firstIndex(where: { $0.id == msgID }) {
            messages[idx].isStreaming = false
            for tIdx in messages[idx].toolCalls.indices where messages[idx].toolCalls[tIdx].isRunning {
                messages[idx].toolCalls[tIdx].status = .interrupted
            }
            if messages[idx].text.isEmpty && messages[idx].toolCalls.isEmpty {
                messages[idx].errorText = "Cancelled"
            }
        }
        activeAssistantMessageID = nil
        activeTurnStartedAt = nil
        state = .ready
        onTurnStopped?()
    }

    func newThread() {
        cancel()
        messages.removeAll()
        threadId = nil
        lastUsage = nil
        if case .error = state {
            state = .ready
        }
    }

    func resumeThread(id: String) {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        cancel()
        threadId = clean
    }

    func setModelPreference(slug: String, effort: String?) {
        let cleanSlug = CodexCommandBuilder.resolvedModel(slug)
        let cleanEffort = modelCatalog.clampedEffort(effort, for: cleanSlug)
        selectedModel = cleanSlug
        selectedEffort = cleanEffort
        hasExplicitModelOverride = true
        defaults.set(cleanSlug, forKey: CodexCommandBuilder.modelPreferenceKey)
        if let cleanEffort {
            defaults.set(cleanEffort, forKey: CodexCommandBuilder.effortPreferenceKey)
        } else {
            defaults.removeObject(forKey: CodexCommandBuilder.effortPreferenceKey)
        }
    }

    /// Loads the dynamic model catalog from `/root/.codex/models_cache.json` (account-entitled)
    /// or falls back to `/root/.codex/models-direct.json` / `codex debug models`, non-blocking over `T_EXEC_PIPE`.
    func fetchModelCatalog(completion: (@MainActor (CodexModelCatalog) -> Void)? = nil) {
        guard isImageInstalled else {
            completion?(modelCatalog)
            return
        }
        var buf = ""
        do {
            _ = try linux.openPipeCommand(
                profile: profile,
                documents: documents,
                command: CodexCommandBuilder.listModelsCommand(),
                cwd: "/root",
                hosts: hostsProvider(),
                customBundle: customBundle,
                onStdout: { bytes in buf += String(decoding: bytes, as: UTF8.self) },
                onStderr: { _ in },
                onExit: { [weak self] _, _ in
                    guard let self else { return }
                    let trimmed = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let data = trimmed.data(using: .utf8),
                       let parsed = CodexCatalogParser.parse(data) {
                        self.modelCatalog = parsed
                        if !self.hasExplicitModelOverride {
                            let saved = self.defaults.string(forKey: CodexCommandBuilder.modelPreferenceKey)
                            self.selectedModel = parsed.defaultModelSlug(savedPreference: saved)
                        }
                        if let eff = self.selectedEffort, let slug = self.selectedModel {
                            self.selectedEffort = parsed.clampedEffort(eff, for: slug)
                        }
                        self.onCatalogLoaded?(parsed)
                    }
                    completion?(self.modelCatalog)
                }
            )
        } catch {
            completion?(modelCatalog)
        }
    }

    /// Scans `/root/.codex/sessions` inside the shared guest VM via `openPipeCommand` for `/resume`.
    func fetchRecentSessions(completion: @escaping @MainActor ([CodexTUISessionEntry]) -> Void) {
        let py = #"""
import glob, json, os, time
paths = sorted(glob.glob("/root/.codex/sessions/**/*.jsonl", recursive=True), key=lambda p: os.path.getmtime(p), reverse=True)[:12]
now = time.time()
out = []
for p in paths:
    sid = ""
    title = ""
    try:
        with open(p, "r", encoding="utf-8", errors="ignore") as f:
            for idx, line in enumerate(f):
                if idx > 40: break
                line = line.strip()
                if not line.startswith("{"): continue
                obj = json.loads(line)
                if not sid:
                    sid = obj.get("id") or obj.get("session_id") or (obj.get("payload") or {}).get("id") or ""
                if not title:
                    payload = obj.get("payload") or {}
                    if obj.get("type") in ("event_msg", "response_item") and isinstance(payload, dict):
                        msg = payload.get("message") or payload.get("text") or ""
                        if isinstance(msg, str) and msg.strip():
                            title = msg.strip().splitlines()[0][:64]
                if sid and title: break
    except Exception:
        pass
    if not sid:
        sid = os.path.splitext(os.path.basename(p))[0]
    age = max(0, int(now - os.path.getmtime(p)))
    lbl = f"{age}s" if age < 60 else (f"{age//60}m" if age < 3600 else (f"{age//3600}h" if age < 86400 else f"{age//86400}d"))
    out.append({"id": sid, "title": title or "Codex session", "updated": lbl})
print(json.dumps(out))
"""#
        let b64 = Data(py.utf8).base64EncodedString()
        let cmd = "printf '%s' '\(b64)' | base64 -d | python3 -"
        var buf = ""
        do {
            _ = try linux.openPipeCommand(
                profile: profile,
                documents: documents,
                command: cmd,
                cwd: "/root",
                hosts: hostsProvider(),
                customBundle: customBundle,
                onStdout: { bytes in buf += String(decoding: bytes, as: UTF8.self) },
                onStderr: { _ in },
                onExit: { _, _ in
                    var entries: [CodexTUISessionEntry] = []
                    if let data = buf.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
                       let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                        for item in arr {
                            if let id = item["id"] as? String, !id.isEmpty {
                                entries.append(CodexTUISessionEntry(
                                    id: id,
                                    title: (item["title"] as? String) ?? "Codex session",
                                    updatedLabel: (item["updated"] as? String) ?? ""
                                ))
                            }
                        }
                    }
                    completion(entries)
                }
            )
        } catch {
            completion([])
        }
    }

    // MARK: - Event Application

    private func consumeStreamStdout(_ bytes: [UInt8]) {
        let events = eventParser.append(Data(bytes))
        for event in events {
            apply(event)
        }
    }

    private func consumeStreamStderr(_ bytes: [UInt8]) {
        stderrBuffer += String(decoding: bytes, as: UTF8.self)
        if stderrBuffer.count > 8192 {
            stderrBuffer = String(stderrBuffer.suffix(4096))
        }
    }

    private func handleTurnExit(code: Int32, runtimeError: String?) {
        if turnCancelledByUser {
            activePipeSID = nil
            return
        }
        activePipeSID = nil
        for event in eventParser.finish() {
            apply(event)
        }

        let trimmedErr = stderrBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if let runtimeError, !runtimeError.isEmpty {
            finishActiveAssistant(error: runtimeError)
            if !sawTerminalTurnEvent { onTurnFinishedError?(runtimeError) }
            state = .ready
            return
        }

        if code != 0 {
            if trimmedErr.localizedCaseInsensitiveContains("not logged in") ||
               trimmedErr.localizedCaseInsensitiveContains("401 unauthorized") ||
               trimmedErr.localizedCaseInsensitiveContains("sign in") {
                finishActiveAssistant(error: "Sign in with ChatGPT to continue.")
                if !sawTerminalTurnEvent { onTurnFinishedError?("Sign in with ChatGPT to continue.") }
                state = .needsAuth(url: CodexDeviceAuthParser.defaultVerificationURL, code: nil, running: false)
                return
            }
            let summary = firstMeaningfulErrorLine(from: trimmedErr) ?? "Codex exited with code \(code)."
            finishActiveAssistant(error: summary)
            if !sawTerminalTurnEvent { onTurnFinishedError?(summary) }
        } else {
            finishActiveAssistant(error: nil)
            if !sawTerminalTurnEvent { onTurnFinishedError?(nil) }
        }
        state = .ready
    }

    private func apply(_ event: CodexEvent) {
        switch event {
        case .threadStarted(let tid):
            threadId = tid

        case .turnStarted:
            break

        case .itemStarted(let item), .itemUpdated(let item), .itemCompleted(let item):
            applyItem(item, completed: {
                if case .itemCompleted = event { return true }
                return false
            }())

        case .turnCompleted(let usage):
            if sawTerminalTurnEvent { return }
            sawTerminalTurnEvent = true
            if let usage { lastUsage = usage }
            finishActiveAssistant(error: nil)

        case .turnFailed(let msg), .error(let msg):
            // Codex CLI emits both an `error` event and a trailing `turn.failed` with the identical message;
            // suppress the second terminal event so neither the message model nor ANSI TUI duplicates it.
            if sawTerminalTurnEvent { return }
            sawTerminalTurnEvent = true
            finishActiveAssistant(error: msg)

        case .ignored:
            break
        }
        onEvent?(event)
    }

    private func applyItem(_ item: CodexStreamItem, completed: Bool) {
        guard let msgID = activeAssistantMessageID,
              let idx = messages.firstIndex(where: { $0.id == msgID }) else { return }

        switch item {
        case .agentMessage(_, let text):
            if !text.isEmpty {
                messages[idx].text = text
            }

        case .reasoning(_, let text):
            if !text.isEmpty {
                messages[idx].reasoning = text
            }

        case .commandExecution(let id, let command, let output, let exitCode, let status):
            let resolvedStatus: CodexItemStatus = completed && status == .inProgress ? .completed : status
            if let tIdx = messages[idx].toolCalls.firstIndex(where: { $0.id == id }) {
                if !command.isEmpty { messages[idx].toolCalls[tIdx].command = command }
                if !output.isEmpty { messages[idx].toolCalls[tIdx].output = output }
                if let exitCode { messages[idx].toolCalls[tIdx].exitCode = exitCode }
                messages[idx].toolCalls[tIdx].status = resolvedStatus
            } else {
                messages[idx].toolCalls.append(CodexToolCall(
                    id: id,
                    command: command,
                    output: output,
                    exitCode: exitCode,
                    status: resolvedStatus
                ))
            }

        case .fileChange(let id, let summary, let status):
            let resolvedStatus: CodexItemStatus = completed && status == .inProgress ? .completed : status
            if let tIdx = messages[idx].toolCalls.firstIndex(where: { $0.id == id }) {
                messages[idx].toolCalls[tIdx].command = summary
                messages[idx].toolCalls[tIdx].status = resolvedStatus
            } else {
                messages[idx].toolCalls.append(CodexToolCall(
                    id: id,
                    command: summary,
                    output: "",
                    exitCode: 0,
                    status: resolvedStatus,
                    isFileChange: true
                ))
            }

        case .other:
            break
        }
    }

    private func finishActiveAssistant(error: String?) {
        let elapsed = activeTurnStartedAt.map { max(1, Int(Date().timeIntervalSince($0).rounded())) }
        activeTurnStartedAt = nil
        guard let msgID = activeAssistantMessageID,
              let idx = messages.firstIndex(where: { $0.id == msgID }) else {
            activeAssistantMessageID = nil
            return
        }
        messages[idx].isStreaming = false
        if messages[idx].workedSeconds == nil {
            messages[idx].workedSeconds = elapsed
        }
        for tIdx in messages[idx].toolCalls.indices where messages[idx].toolCalls[tIdx].isRunning {
            messages[idx].toolCalls[tIdx].status = error == nil ? .completed : .failed
        }
        if let error, !error.isEmpty {
            messages[idx].errorText = error
        }
        activeAssistantMessageID = nil
    }

    private func firstMeaningfulErrorLine(from stderr: String) -> String? {
        let lines = stderr.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Reading additional input") }
        return lines.first(where: { $0.localizedCaseInsensitiveContains("error") }) ?? lines.last
    }
}
