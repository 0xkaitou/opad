import Foundation

/// Pure Swift state machine for opt-in local predictive echo on high-latency SSH links.
/// Speculatively echoes printable ASCII keystrokes and reconciles against authoritative
/// remote PTY output, automatically pausing in alternate-screen TUI apps, password prompts,
/// and whenever no server echo arrives within `echoTimeout` (default 1.0 s).
struct PredictiveEchoEngine: Equatable {
    enum InputAction: Equatable {
        case none
        case append(String)
        case backspace
        case clear(previousCount: Int)
    }

    struct ReconcileResult: Equatable {
        var previousDisplayedCount: Int
        var remainingPending: String
        var confirmedCount: Int
        var pausedReason: PauseReason?
    }

    enum PauseReason: Equatable {
        case disabled
        case alternateScreen
        case passwordPrompt
        case echoTimeout
    }

    var enabled: Bool
    var echoTimeout: TimeInterval
    private(set) var inAlternateScreen = false
    private(set) var passwordPromptActive = false
    private(set) var timedOut = false
    private(set) var pending: String = ""
    private var oldestPendingAt: TimeInterval?
    private var recentOutputTail: String = ""

    init(enabled: Bool = false, echoTimeout: TimeInterval = 1.0) {
        self.enabled = enabled
        self.echoTimeout = echoTimeout
    }

    var pauseReason: PauseReason? {
        if !enabled { return .disabled }
        if inAlternateScreen { return .alternateScreen }
        if passwordPromptActive { return .passwordPrompt }
        if timedOut { return .echoTimeout }
        return nil
    }

    var isActive: Bool { pauseReason == nil }

    mutating func reset() {
        inAlternateScreen = false
        passwordPromptActive = false
        timedOut = false
        pending = ""
        oldestPendingAt = nil
        recentOutputTail = ""
    }

    /// Evaluates whether unconfirmed predictions have waited longer than `echoTimeout`.
    /// Returns the number of characters that should be erased from local speculative display.
    mutating func checkTimeout(now: TimeInterval) -> Int {
        guard !pending.isEmpty, let started = oldestPendingAt, now - started >= echoTimeout else { return 0 }
        let count = pending.count
        pending = ""
        oldestPendingAt = nil
        timedOut = true
        return count
    }

    mutating func recordLocalInput(_ bytes: ArraySlice<UInt8>, now: TimeInterval) -> InputAction {
        if !pending.isEmpty, let started = oldestPendingAt, now - started >= echoTimeout {
            let count = pending.count
            pending = ""
            oldestPendingAt = nil
            timedOut = true
            return .clear(previousCount: count)
        }

        // Enter clears pending predictions and ends a password-prompt suppression window.
        if bytes.contains(0x0d) || bytes.contains(0x0a) {
            passwordPromptActive = false
            recentOutputTail = ""
            let previous = pending.count
            pending = ""
            oldestPendingAt = nil
            return previous > 0 ? .clear(previousCount: previous) : .none
        }

        // Backspace removes the last speculative character if present.
        if bytes.count == 1, let byte = bytes.first, byte == 0x7f || byte == 0x08 {
            guard !pending.isEmpty else { return .none }
            pending.removeLast()
            if pending.isEmpty { oldestPendingAt = nil }
            return .backspace
        }

        // Any escape sequence or control byte clears speculation to avoid cursor drift.
        if bytes.contains(where: { $0 < 0x20 || $0 > 0x7e }) {
            let previous = pending.count
            pending = ""
            oldestPendingAt = nil
            return previous > 0 ? .clear(previousCount: previous) : .none
        }

        guard isActive else { return .none }
        let text = String(decoding: bytes, as: UTF8.self)
        guard !text.isEmpty else { return .none }
        if pending.isEmpty { oldestPendingAt = now }
        pending.append(contentsOf: text)
        return .append(text)
    }

    mutating func reconcileRemoteOutput(_ bytes: ArraySlice<UInt8>, now: TimeInterval) -> ReconcileResult {
        let previousCount = pending.count
        let text = String(decoding: bytes, as: UTF8.self)
        updateModes(with: text)

        // Receiving server output clears an earlier silence timeout unless still suppressed.
        if !bytes.isEmpty { timedOut = false }

        if !isActive {
            pending = ""
            oldestPendingAt = nil
            return ReconcileResult(
                previousDisplayedCount: previousCount,
                remainingPending: "",
                confirmedCount: 0,
                pausedReason: pauseReason
            )
        }

        guard !pending.isEmpty else {
            return ReconcileResult(
                previousDisplayedCount: 0,
                remainingPending: "",
                confirmedCount: 0,
                pausedReason: nil
            )
        }

        // Compare incoming plain echoed bytes against the speculative prefix.
        var confirmed = 0
        var divergent = false
        for byte in bytes {
            if byte < 0x20 || byte > 0x7e {
                divergent = true
                break
            }
            let scalar = Character(UnicodeScalar(byte))
            if let first = pending.first, first == scalar {
                pending.removeFirst()
                confirmed += 1
            } else {
                divergent = true
                break
            }
        }

        if divergent {
            pending = ""
            oldestPendingAt = nil
        } else if pending.isEmpty {
            oldestPendingAt = nil
        } else if confirmed > 0 {
            oldestPendingAt = now
        }

        return ReconcileResult(
            previousDisplayedCount: previousCount,
            remainingPending: pending,
            confirmedCount: confirmed,
            pausedReason: pauseReason
        )
    }

    private mutating func updateModes(with chunk: String) {
        recentOutputTail.append(contentsOf: chunk)
        if recentOutputTail.count > 256 {
            recentOutputTail = String(recentOutputTail.suffix(256))
        }

        // Detect alternate-screen buffer enter/leave (nvim, vim, btop, less, tmux, etc.).
        let enterTokens = ["\u{1b}[?1049h", "\u{1b}[?1047h", "\u{1b}[?47h"]
        let exitTokens = ["\u{1b}[?1049l", "\u{1b}[?1047l", "\u{1b}[?47l"]
        let lastEnter = enterTokens.compactMap { recentOutputTail.range(of: $0, options: .backwards)?.upperBound }.max()
        let lastExit = exitTokens.compactMap { recentOutputTail.range(of: $0, options: .backwards)?.upperBound }.max()
        if let lastEnter, lastExit == nil || lastEnter > lastExit! {
            inAlternateScreen = true
        } else if let lastExit, lastEnter == nil || lastExit > lastEnter! {
            inAlternateScreen = false
        }

        // Detect common password / passphrase / OTP prompts on the latest line.
        let lastLine = recentOutputTail
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .last
            .map(String.init) ?? recentOutputTail
        let lower = lastLine.lowercased()
        let promptMarkers = ["password:", "passphrase", "enter pin", "verification code:", "[sudo]"]
        if promptMarkers.contains(where: { lower.contains($0) }) {
            passwordPromptActive = true
        } else if chunk.contains("\n") || chunk.contains("\r") {
            passwordPromptActive = false
        }
    }
}
