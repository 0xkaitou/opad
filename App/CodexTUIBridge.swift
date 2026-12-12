// MIT License — Native ARM64 Swift ANSI TUI Bridge inside OPad SwiftTerm
import Foundation
import QuartzCore
import UIKit

/// Connects `CodexTUIState` (pure ANSI renderer & editor) directly to SwiftTerm (`view.feed(text:)`)
/// and OPad's `CodexTileController` (`T_EXEC_PIPE` JSONL runner over shared TinyEMU Linux VM).
@MainActor
final class CodexTUIBridge {
    let controller: CodexTileController
    private(set) var state: CodexTUIState

    private let feedANSI: (String) -> Void
    private let feedLiveANSI: ((String) -> Void)?
    private let onLivePaneRowsChanged: ((Int) -> Void)?
    private let onScrollTranscriptToBottom: (() -> Void)?
    private let onOpenURL: ((String) -> Void)?
    private let onNotification: ((AgentNotificationEvent) -> Void)?
    private let onLongScreenshot: (() -> Void)?
    private let onExit: () -> Void

    private var tickTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var pendingResize: (cols: Int, rows: Int)?
    private var hasSettledInitialGeometry = false
    private var lastLivePaneANSI: String = ""
    private var lastReportedLiveRows: Int = -1
    private var pendingInitialPrompt: String?
    private var lastCopiedAuthCode: String?
    private var openedAuthBrowserForCurrentLogin = false
    private var latestAssistantReplyForTurn: String?
    private var notifiedForCurrentTurn = false
    private var notifiedNeedsAuthForCycle = false
    private var stopped = false

    /// Test observability: records keystroke-to-`feedANSI()` latency in milliseconds.
    private(set) var keystrokeLatenciesMs: [Double] = []
    /// Test observability: full ANSI stream fed into SwiftTerm.
    var onANSIOutputForTests: ((String) -> Void)?

    init(
        linux: OnDeviceLinuxController,
        documents: URL,
        profile: String = OnDeviceLinux.defaultProfile,
        workingDirectory: String = CodexInlineRequest.defaultWorkingDirectory,
        initialPrompt: String? = nil,
        initialModel: String? = nil,
        cols: Int,
        rows: Int,
        palette: OmarchyPalette?,
        hostsProvider: @escaping () -> [Host] = { [] },
        customBundle: OnDeviceLinuxImageManager.ResolvedBundle? = nil,
        extraConfigOverrides: [String] = [],
        skipAuthCheck: Bool = false,
        splitLivePane: Bool = false,
        feedANSI: @escaping (String) -> Void,
        feedLiveANSI: ((String) -> Void)? = nil,
        onLivePaneRowsChanged: ((Int) -> Void)? = nil,
        onScrollTranscriptToBottom: (() -> Void)? = nil,
        onOpenURL: ((String) -> Void)? = nil,
        onNotification: ((AgentNotificationEvent) -> Void)? = nil,
        onLongScreenshot: (() -> Void)? = nil,
        onExit: @escaping () -> Void
    ) {
        self.feedANSI = feedANSI
        self.feedLiveANSI = feedLiveANSI
        self.onLivePaneRowsChanged = onLivePaneRowsChanged
        self.onScrollTranscriptToBottom = onScrollTranscriptToBottom
        self.onOpenURL = onOpenURL
        self.onNotification = onNotification
        self.onLongScreenshot = onLongScreenshot
        self.onExit = onExit

        let trimmedPrompt = initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pendingInitialPrompt = (trimmedPrompt?.isEmpty == false) ? trimmedPrompt : nil

        // Do not pass initialPrompt to controller directly so our TUI state owns rendering & static emit of turn 1.
        let ctrl = CodexTileController(
            linux: linux,
            documents: documents,
            profile: profile,
            workingDirectory: workingDirectory,
            initialPrompt: nil,
            initialModel: initialModel,
            hostsProvider: hostsProvider,
            customBundle: customBundle,
            onExit: nil
        )
        if let explicit = initialModel?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            ctrl.selectedModel = explicit
        } else if ctrl.selectedModel == nil {
            ctrl.selectedModel = CodexCommandBuilder.defaultModel
        }
        ctrl.extraConfigOverrides = extraConfigOverrides
        ctrl.skipAuthCheck = skipAuthCheck
        self.controller = ctrl

        self.state = CodexTUIState(
            cols: cols,
            rows: rows,
            cwd: workingDirectory,
            model: ctrl.selectedModel,
            reasoningEffort: ctrl.selectedEffort,
            catalog: ctrl.modelCatalog,
            tints: CodexTUITints(palette: palette),
            splitLivePane: splitLivePane
        )

        wireControllerCallbacks()
    }

    private func wireControllerCallbacks() {
        controller.onEvent = { [weak self] event in
            guard let self, !self.stopped else { return }
            switch event {
            case .itemUpdated(.agentMessage(_, let text)), .itemCompleted(.agentMessage(_, let text)):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.latestAssistantReplyForTurn = text
                }
            default:
                break
            }
            let frame = self.state.applyCodexEvent(event)
            self.emit(frame)
            self.syncTickTimer()
            switch event {
            case .turnCompleted:
                if !self.notifiedForCurrentTurn {
                    self.notifiedForCurrentTurn = true
                    self.onNotification?(.turnCompleted(summary: self.latestAssistantReplyForTurn))
                }
            case .turnFailed(let msg), .error(let msg):
                if !self.notifiedForCurrentTurn {
                    self.notifiedForCurrentTurn = true
                    self.onNotification?(.turnFailed(error: msg))
                }
            default:
                break
            }
        }

        controller.onTurnStopped = { [weak self] in
            guard let self, !self.stopped else { return }
            // User-cancelled Stop/Esc turns must never trigger a completion or failure notification.
            self.notifiedForCurrentTurn = true
            self.latestAssistantReplyForTurn = nil
            let frame = self.state.handleTurnStopped()
            self.emit(frame)
            self.syncTickTimer()
        }

        controller.onTurnFinishedError = { [weak self] err in
            guard let self, !self.stopped else { return }
            guard self.state.isRunningTurn else { return }
            let ev: CodexEvent = err.map { .turnFailed(message: $0) } ?? .turnCompleted(usage: nil)
            let frame = self.state.applyCodexEvent(ev)
            self.emit(frame)
            self.syncTickTimer()
            if !self.notifiedForCurrentTurn {
                self.notifiedForCurrentTurn = true
                if let err {
                    self.onNotification?(.turnFailed(error: err))
                } else {
                    self.onNotification?(.turnCompleted(summary: self.latestAssistantReplyForTurn))
                }
            }
        }

        controller.onStateChanged = { [weak self] next in
            guard let self, !self.stopped else { return }
            self.handleControllerState(next)
        }

        controller.onCatalogLoaded = { [weak self] catalog in
            guard let self, !self.stopped else { return }
            if let m = self.controller.selectedModel, !m.isEmpty {
                self.state.modelSlug = m
            }
            self.state.reasoningEffort = self.controller.selectedEffort
            let frame = self.state.updateModelCatalog(catalog)
            self.emit(frame)
        }
    }

    func start(clearScreen: Bool = true) {
        guard !stopped else { return }
        hasSettledInitialGeometry = false
        lastLivePaneANSI = ""
        lastReportedLiveRows = -1
        let frame = state.startFrame(clearScreen: clearScreen)
        emit(frame)
        syncTickTimer()
        controller.prepare(force: true)
        handleControllerState(controller.state)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        tickTask?.cancel()
        tickTask = nil
        resizeTask?.cancel()
        resizeTask = nil
        controller.cancel()
        controller.cancelDeviceAuth()
    }

    /// Direct `< 0.1 ms` native ARM64 input path from SwiftTerm `send(source:data:)`.
    func handleInput(_ data: Data) {
        guard !stopped, !data.isEmpty else { return }
        let t0 = CACurrentMediaTime()
        let frame = state.handleRawInput(data)
        emit(frame)
        let elapsedMs = (CACurrentMediaTime() - t0) * 1000.0
        keystrokeLatenciesMs.append(elapsedMs)
        if keystrokeLatenciesMs.count > 256 {
            keystrokeLatenciesMs.removeFirst(keystrokeLatenciesMs.count - 256)
        }
        syncTickTimer()
    }

    /// Applies the initial launch geometry immediately (0 ms lag, zero mid-screen flash) and debounces
    /// active split-pane drag bursts (90 ms) before performing one clean clear + static re-emit.
    func scheduleResize(cols: Int, rows: Int) {
        guard !stopped, cols > 0, rows > 0 else { return }
        guard cols != state.cols || rows != state.rows else {
            hasSettledInitialGeometry = true
            return
        }
        let splitRowOnly = state.splitLivePane && cols == state.cols
        let immediateLaunchSettle = !hasSettledInitialGeometry
            || splitRowOnly
            || (state.items.isEmpty && !state.isRunningTurn && state.overlay == .none && state.editor.isEmpty)
        if immediateLaunchSettle {
            hasSettledInitialGeometry = true
            pendingResize = nil
            resizeTask?.cancel()
            resizeTask = nil
            let frame = state.handleResize(cols: cols, rows: rows)
            emit(frame)
            syncTickTimer()
            return
        }
        pendingResize = (cols, rows)
        resizeTask?.cancel()
        resizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, !Task.isCancelled, !self.stopped, let size = self.pendingResize else { return }
            self.pendingResize = nil
            let frame = self.state.handleResize(cols: size.cols, rows: size.rows)
            self.emit(frame)
            self.syncTickTimer()
        }
    }

    /// Live Omarchy theme switch — updates soft prompt-band & diff tints and redraws cleanly.
    func updateTheme(palette: OmarchyPalette?) {
        guard !stopped else { return }
        let nextTints = CodexTUITints(palette: palette)
        guard nextTints != state.tints else { return }
        let frame = state.updateTheme(tints: nextTints)
        emit(frame)
    }

    /// Exits cleanly to the hosting shell (erasing live composer, preserving scrollback).
    func exitCleanly() {
        guard !stopped else { return }
        let seq = state.renderExitSequence()
        if !seq.isEmpty {
            feedANSI(seq)
            onANSIOutputForTests?(seq)
        }
        stop()
        onExit()
    }

    // MARK: - Controller State & Action Execution

    private func handleControllerState(_ next: CodexSessionState) {
        switch next {
        case .ready:
            notifiedNeedsAuthForCycle = false
            if case .login = state.overlay {
                lastCopiedAuthCode = nil
                openedAuthBrowserForCurrentLogin = false
                emit(state.dismissLoginOverlay(authenticated: true))
            }
            if let initial = pendingInitialPrompt {
                pendingInitialPrompt = nil
                latestAssistantReplyForTurn = nil
                notifiedForCurrentTurn = false
                let frame = state.beginTurn(prompt: initial)
                emit(frame)
                controller.send(prompt: initial)
                syncTickTimer()
            }

        case .needsAuth(let url, let code, let running):
            let resolvedURL = url ?? CodexDeviceAuthParser.defaultVerificationURL
            if !notifiedNeedsAuthForCycle {
                notifiedNeedsAuthForCycle = true
                onNotification?(.needsAuth)
            }
            if !running && code == nil && state.overlay == .none {
                // Auto-start device auth immediately when unauthenticated
                openedAuthBrowserForCurrentLogin = false
                lastCopiedAuthCode = nil
                emit(state.setLoginOverlay(url: resolvedURL, code: nil, running: true))
                controller.startDeviceAuth()
                syncTickTimer()
                return
            }
            if let code, !code.isEmpty, code != lastCopiedAuthCode {
                lastCopiedAuthCode = code
                UIPasteboard.general.string = code
                if !openedAuthBrowserForCurrentLogin {
                    openedAuthBrowserForCurrentLogin = true
                    onOpenURL?(resolvedURL)
                }
            }
            emit(state.setLoginOverlay(url: resolvedURL, code: code, running: running))
            syncTickTimer()

        case .error(let msg):
            emit(state.appendError(msg))

        case .booting, .running, .needsDownload:
            break
        }
    }

    /// Replays the latest pinned bottom pane frame after `codexLiveView` mounts or changes bounds.
    func replayLivePane() {
        guard !stopped, state.splitLivePane else { return }
        if lastLivePaneANSI.isEmpty {
            let built = state.buildPinnedLivePane()
            if built.rows != lastReportedLiveRows {
                lastReportedLiveRows = built.rows
                onLivePaneRowsChanged?(built.rows)
            }
            lastLivePaneANSI = built.ansi
        }
        if !lastLivePaneANSI.isEmpty {
            feedLiveANSI?(lastLivePaneANSI)
        }
    }

    private func emit(_ frame: CodexTUIFrame) {
        if !frame.ansiOutput.isEmpty {
            feedANSI(frame.ansiOutput)
            onANSIOutputForTests?(frame.ansiOutput)
        }
        if state.splitLivePane {
            if frame.livePaneRows != lastReportedLiveRows {
                lastReportedLiveRows = frame.livePaneRows
                onLivePaneRowsChanged?(frame.livePaneRows)
            }
            if !frame.livePaneANSI.isEmpty && frame.livePaneANSI != lastLivePaneANSI {
                lastLivePaneANSI = frame.livePaneANSI
                feedLiveANSI?(frame.livePaneANSI)
            }
            if frame.scrollTranscriptToBottom {
                onScrollTranscriptToBottom?()
            }
        }
        for action in frame.actions {
            execute(action)
        }
    }

    private func execute(_ action: CodexTUIAction) {
        switch action {
        case .sendPrompt(let text, let interruptActive):
            if interruptActive {
                controller.cancel()
            }
            latestAssistantReplyForTurn = nil
            notifiedForCurrentTurn = false
            controller.send(prompt: text)

        case .stopActiveTurn:
            controller.cancel()

        case .newThread:
            controller.newThread()

        case .startLogin:
            lastCopiedAuthCode = nil
            openedAuthBrowserForCurrentLogin = false
            controller.startDeviceAuth()

        case .openURL(let url):
            onOpenURL?(url)

        case .copyText(let text, let notice):
            UIPasteboard.general.string = text
            let frame = state.appendNote(notice)
            if !frame.ansiOutput.isEmpty {
                feedANSI(frame.ansiOutput)
                onANSIOutputForTests?(frame.ansiOutput)
            }

        case .requestResumeList:
            let loading = state.appendNote("Loading recent Codex sessions…")
            if !loading.ansiOutput.isEmpty {
                feedANSI(loading.ansiOutput)
                onANSIOutputForTests?(loading.ansiOutput)
            }
            controller.fetchRecentSessions { [weak self] entries in
                guard let self, !self.stopped else { return }
                let frame = self.state.showResumePicker(sessions: entries)
                self.emit(frame)
            }

        case .selectResumeThread(let id):
            controller.resumeThread(id: id)

        case .selectModel(let slug, let effort):
            controller.setModelPreference(slug: slug, effort: effort)

        case .requestModelCatalogRefresh:
            controller.fetchModelCatalog()

        case .captureLongScreenshot:
            onLongScreenshot?()

        case .exitToShell:
            // `handleRawInput` already emitted `renderExitSequence()` in `frame.ansiOutput`
            stop()
            onExit()
        }
    }

    private func syncTickTimer() {
        let needsTick: Bool = {
            if state.isHeroAnimating { return true }
            if state.isRunningTurn { return true }
            if case .login(_, _, let running) = state.overlay, running { return true }
            return false
        }()
        if needsTick {
            guard tickTask == nil else { return }
            tickTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(75))
                    guard let self, !Task.isCancelled, !self.stopped else { return }
                    let stillActive: Bool = {
                        if self.state.isHeroAnimating { return true }
                        if self.state.isRunningTurn { return true }
                        if case .login(_, _, let r) = self.state.overlay, r { return true }
                        return false
                    }()
                    guard stillActive else {
                        self.tickTask = nil
                        return
                    }
                    let frame = self.state.advanceTick()
                    self.emit(frame)
                }
            }
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
    }
}
