import Foundation

/// Main-actor controller that binds `PredictiveEchoEngine` to a live SwiftTerm terminal view.
/// Speculative keystrokes are rendered in dim + underlined ANSI attributes and cleanly rewound
/// right before authoritative remote PTY bytes are fed into the terminal emulator.
@MainActor final class PredictiveEchoController {
    private var engine: PredictiveEchoEngine
    private var displayedCount = 0
    private var timeoutTask: Task<Void, Never>?
    var onErase: ((String) -> Void)?

    init(enabled: Bool = false) {
        engine = PredictiveEchoEngine(enabled: enabled)
    }

    var isEnabled: Bool {
        get { engine.enabled }
        set {
            guard engine.enabled != newValue else { return }
            engine.enabled = newValue
            if !newValue { clearDisplayed() }
        }
    }

    var isActive: Bool { engine.isActive }
    var pauseReason: PredictiveEchoEngine.PauseReason? { engine.pauseReason }

    func reset() {
        timeoutTask?.cancel()
        timeoutTask = nil
        displayedCount = 0
        engine.reset()
    }

    func handleLocalInput(
        _ bytes: ArraySlice<UInt8>,
        cursorX: Int,
        columns: Int,
        feed: (String) -> Void
    ) {
        let now = Date().timeIntervalSinceReferenceDate
        // Avoid speculating across a terminal line wrap.
        if displayedCount + bytes.count >= max(1, columns - cursorX - 1),
           bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) {
            clearDisplayed(feed: feed)
            return
        }
        let action = engine.recordLocalInput(bytes, now: now)
        switch action {
        case .none:
            break
        case .append(let text):
            feed(Self.styled(text))
            displayedCount += text.count
            armTimeout()
        case .backspace:
            if displayedCount > 0 {
                feed("\u{1b}[1D\u{1b}[K")
                displayedCount -= 1
            }
            if displayedCount == 0 {
                timeoutTask?.cancel()
                timeoutTask = nil
            }
        case .clear:
            clearDisplayed(feed: feed)
        }
    }

    func handleRemoteOutput(
        _ bytes: ArraySlice<UInt8>,
        feedControl: (String) -> Void,
        feedRaw: (ArraySlice<UInt8>) -> Void
    ) {
        if displayedCount > 0 {
            feedControl(Self.rewindSequence(count: displayedCount))
            displayedCount = 0
        }
        timeoutTask?.cancel()
        timeoutTask = nil

        feedRaw(bytes)

        let now = Date().timeIntervalSinceReferenceDate
        let result = engine.reconcileRemoteOutput(bytes, now: now)
        if !result.remainingPending.isEmpty {
            feedControl(Self.styled(result.remainingPending))
            displayedCount = result.remainingPending.count
            armTimeout()
        }
    }

    private func clearDisplayed(feed: (String) -> Void) {
        timeoutTask?.cancel()
        timeoutTask = nil
        if displayedCount > 0 {
            let seq = Self.rewindSequence(count: displayedCount)
            displayedCount = 0
            feed(seq)
        }
    }

    private func clearDisplayed() {
        clearDisplayed { seq in onErase?(seq) }
    }

    private func armTimeout() {
        timeoutTask?.cancel()
        let timeout = engine.echoTimeout
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(Int((timeout * 1000).rounded()))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            let now = Date().timeIntervalSinceReferenceDate
            let cleared = self.engine.checkTimeout(now: now)
            if cleared > 0 || self.displayedCount > 0 {
                self.clearDisplayed()
            }
        }
    }

    static func styled(_ text: String) -> String {
        "\u{1b}[2;4m" + text + "\u{1b}[0m"
    }

    static func rewindSequence(count: Int) -> String {
        guard count > 0 else { return "" }
        return "\u{1b}[\(count)D\u{1b}[K"
    }
}
