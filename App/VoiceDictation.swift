import AVFoundation
import Combine
import GameController
import Speech
import SwiftUI

@MainActor final class VoiceDictationController: ObservableObject {
    @Published private(set) var state = VoiceDictationState() {
        didSet {
            guard state.phase != oldValue.phase else { return }
            log("state->\(state.phase)")
            onPhaseChange?(state.phase)
        }
    }

    var onCommitText: ((String) -> Void)?
    var onNotify: ((String, NotificationKind) -> Void)?
    /// Fires in `didSet` after `state.phase` settles — never inside `@Published`'s `willSet`.
    var onPhaseChange: ((DictationPhase) -> Void)?

    private var recognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine = AVAudioEngine()
    private var hasInputTap = false

    /// `dictation` block from omarchy-pad.json; nil means Apple recognition.
    var engineConfig: DictationEngineConfig? {
        didSet {
            if usesHTTP { warmStandbyIfEligible(reason: "config") }
            else { suspendStandby(reason: "engine-non-http") }
        }
    }
    /// Keeps an HTTP dictation audio engine warm in foreground so key-down captures at t=0 with
    /// zero CoreAudio cold-start delay (enabled in production by `WindowManager`; opt-in for tests).
    var standbyEnabled = false {
        didSet {
            if standbyEnabled { warmStandbyIfEligible(reason: "enabled") }
            else { suspendStandby(reason: "disabled") }
        }
    }
    /// Settings › "Instant dictation (keeps mic open)" (`DictationStandbyPolicy`). On (default): keeps the HTTP
    /// capture engine warm for `standbyIdleTimeout` (refreshed by typing) so first words are never clipped. Off: opens
    /// only for a dictation and closes `afterUseIdleTimeout` after the last one, so iPadOS shows no orange dot.
    var instantStandby = DictationStandbyPolicy.instantDefault {
        didSet {
            guard instantStandby != oldValue else { return }
            if instantStandby { warmStandbyIfEligible(reason: "instant-on") }
            else if !state.isActive, !isPrimed, !isTranscribing { suspendStandby(reason: "instant-off") }
        }
    }
    /// Set by a real dictation (key-down prime or a direct start); cleared whenever the standby is torn down.
    private(set) var armedByUse = false
    /// Test seam: the warm window after a dictation when Instant dictation is off.
    var afterUseIdleTimeout = DictationStandbyPolicy.afterUseIdle
    /// A real dictation began (key-down prime or a direct start): from now until the standby is torn down, the
    /// engine may stay warm for the next utterance.
    func noteDictationUse() { armedByUse = true }
    private var idleTimeout: TimeInterval {
        instantStandby ? Self.standbyIdleTimeout : afterUseIdleTimeout
    }
    /// Host shell guard (unlocked and no screensaver).
    var canKeepStandby: () -> Bool = { true }
    /// Test seam: whether the app is currently foreground-active.
    var isForeground: () -> Bool = { UIApplication.shared.applicationState == .active }
    /// Test seam: whether microphone record permission is already granted.
    var hasRecordPermission: () -> Bool = { AVAudioApplication.shared.recordPermission == .granted }
    /// Test seam: builds a new audio capture instance.
    var makeCapture: () -> DictationAudioCapture = { DictationAudioCapture() }
    /// Test seam: HTTP transport for `finishHTTPDictation()`.
    var httpTransport: (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }
    /// Test seam: overrides `postReleaseTail` wait before stopping audio capture.
    var postReleaseTailOverride: TimeInterval? = nil
    /// Idle timeout before warm standby releases the audio engine and session.
    static let standbyIdleTimeout: TimeInterval = DictationStandbyPolicy.instantIdle

    private let audioQueue = DispatchQueue(label: "org.omarchypad.dictation.audio", qos: .userInitiated)
    private var standbyCapture: DictationAudioCapture? { didSet { refreshMicInputLive() } }
    private var isWarmingStandby = false
    private var standbyIdleTask: Task<Void, Never>?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var webMicObserver: AnyCancellable?

    private var capture: DictationAudioCapture? { didSet { refreshMicInputLive() } }
    /// The microphone input is running (warm standby or an utterance), so iPadOS shows its orange privacy dot.
    @Published private(set) var micInputLive = false
    private func refreshMicInputLive() {
        let live = standbyCapture != nil || capture != nil
        if live != micInputLive { micInputLive = live }
    }
    private var pendingColdPrime: Task<DictationAudioCapture?, Never>?
    private var pendingColdPrimeID: UUID?
    private var primeExpiry: Task<Void, Never>?
    private var isPrimed = false
    private var isTranscribing = false
    private var pttStarted = false
    private var preview = DictationPreviewScheduler()
    private var previewTask: Task<Void, Never>?
    private var usesHTTP: Bool { DictationEngineConfig.effectiveKind(engineConfig) == .http }
    /// True when the warm standby capture is running and ready for 0 ms arming.
    var isStandbyReady: Bool { standbyCapture?.isStandbyReady == true }
    /// Audio kept after the key is released so the last word is not clipped.
    static let postReleaseTail: TimeInterval = 0.15

    init() {
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.warmStandbyIfEligible(reason: "active") }
            })
        }
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification, UIScene.willDeactivateNotification] {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.suspendStandby(reason: "resign") }
            })
        }
        lifecycleObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeRaw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            MainActor.assumeIsolated {
                if AVAudioSession.InterruptionType(rawValue: typeRaw) == .ended {
                    self?.warmStandbyIfEligible(reason: "interruption-ended")
                }
            }
        })
        webMicObserver = WebMicTracker.shared.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if WebMicTracker.shared.webCapturing {
                    self.suspendStandby(reason: "web-mic")
                } else {
                    self.warmStandbyIfEligible(reason: "web-mic-ended")
                }
            }
        }
    }

    deinit {
        let center = NotificationCenter.default
        for token in lifecycleObservers { center.removeObserver(token) }
    }

    private func log(_ event: String) { DictationDiagnostics.shared.log(event) }

    /// Keeps the warm standby engine alive while the user is actively typing/dictating, or re-warms
    /// it in the background after an idle cooldown.
    func noteActivity() {
        guard standbyEnabled, usesHTTP, DictationStandbyPolicy.keystrokeKeepsWarm(instant: instantStandby) else { return }
        if standbyCapture?.isStandbyReady == true {
            resetStandbyIdleTimer()
        } else {
            warmStandbyIfEligible(reason: "activity")
        }
    }

    /// Asynchronously warms the standby audio engine off the main thread so key-down capture starts in < 1 ms.
    func warmStandbyIfEligible(reason: String = "manual") {
        guard standbyEnabled, usesHTTP, DictationStandbyPolicy.mayWarm(instant: instantStandby, armedByUse: armedByUse),
              canKeepStandby(), hasRecordPermission(), !WebMicTracker.shared.webCapturing, isForeground(),
              !isWarmingStandby else { return }
        if standbyCapture?.isStandbyReady == true {
            resetStandbyIdleTimer()
            return
        }
        if let stale = standbyCapture {
            standbyCapture = nil
            audioQueue.async { _ = stale.stop() }
        }
        isWarmingStandby = true
        let cap = makeCapture()
        cap.onInvalidated = { [weak self, weak cap] in
            Task { @MainActor [weak self] in
                guard let self, let cap else { return }
                self.handleStandbyInvalidated(cap)
            }
        }
        let startedAt = CACurrentMediaTime()
        audioQueue.async { [weak self] in
            do {
                let info = try cap.startStandby()
                let elapsedMs = Int((CACurrentMediaTime() - startedAt) * 1000)
                Task { @MainActor [weak self] in
                    guard let self else { _ = cap.stop(); return }
                    self.isWarmingStandby = false
                    guard self.standbyEnabled, self.usesHTTP,
                          DictationStandbyPolicy.mayWarm(instant: self.instantStandby, armedByUse: self.armedByUse),
                          self.canKeepStandby(), !WebMicTracker.shared.webCapturing, self.isForeground() else {
                        self.audioQueue.async { _ = cap.stop() }
                        return
                    }
                    self.standbyCapture = cap
                    self.resetStandbyIdleTimer()
                    self.log("standby ready ms=\(elapsedMs) hz=\(info.sampleRate) ch=\(info.channels) reason=\(reason)")
                }
            } catch {
                let ns = error as NSError
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isWarmingStandby = false
                    self.log("standby failed reason=\(reason) err=\(ns.domain) \(ns.code)")
                }
            }
        }
    }

    /// Tears down the warm standby engine (e.g. background, lock, screensaver, web mic call, idle).
    func suspendStandby(reason: String) {
        standbyIdleTask?.cancel()
        standbyIdleTask = nil
        armedByUse = false
        guard let cap = standbyCapture else { return }
        standbyCapture = nil
        log("standby suspended reason=\(reason)")
        // If an utterance is actively using `cap`, let `finishHTTPDictation` / `discardPrimed` stop it when done.
        if capture !== cap {
            audioQueue.async { _ = cap.stop() }
        }
    }

    private func handleStandbyInvalidated(_ cap: DictationAudioCapture) {
        if standbyCapture === cap {
            standbyCapture = nil
            standbyIdleTask?.cancel()
            standbyIdleTask = nil
        }
    }

    private func resetStandbyIdleTimer() {
        standbyIdleTask?.cancel()
        let timeout = idleTimeout
        standbyIdleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard !self.state.isActive, !self.isPrimed, !self.isTranscribing else {
                self.resetStandbyIdleTimer()
                return
            }
            self.suspendStandby(reason: "idle")
        }
    }

    private func schedulePrimeExpiry() {
        primeExpiry?.cancel()
        primeExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self, self.isPrimed else { return }
            self.discardPrimed()
        }
    }

    func toggle(source: String = "unknown") {
        log("toggle source=\(source) phase=\(state.phase) guidedAccess=\(UIAccessibility.isGuidedAccessEnabled)")
        if isTranscribing { return }
        if state.isActive {
            stopAndCommit()
        } else {
            start(source: source)
        }
    }

    /// Key-down: begin recording immediately (t=0) so nothing said during the hold threshold is lost.
    /// When standby is warm this arms in < 1 ms with 250 ms of pre-roll; otherwise, with Instant dictation on, it
    /// starts cold on the audio queue without blocking the main thread or skewing the hold timer. A key-down is not yet
    /// a dictation (Ctrl+C, a Right-Option chord), so it never arms the after-use standby, and with Instant dictation
    /// off it never opens a closed microphone: that waits for `start`.
    func prime() {
        guard usesHTTP, !state.isActive, !isPrimed, !isTranscribing, hasRecordPermission() else { return }
        let t0 = CACurrentMediaTime()
        if let standby = standbyCapture, !WebMicTracker.shared.webCapturing, let armed = standby.beginUtterance() {
            let ms = Int((CACurrentMediaTime() - t0) * 1000)
            capture = standby
            isPrimed = true
            resetStandbyIdleTimer()
            log("prime capture warm ms=\(ms) preRollMs=\(armed.preRollMs) hz=\(armed.info.sampleRate) ch=\(armed.info.channels)")
            schedulePrimeExpiry()
            return
        }
        guard DictationStandbyPolicy.primeMayOpenMic(instant: instantStandby) else {
            log("prime skipped: the microphone opens when dictation starts")
            return
        }
        // Cold fallback: start off the main thread so UI + hold timer never stall.
        isPrimed = true
        let primeID = UUID()
        pendingColdPrimeID = primeID
        let cap = makeCapture()
        let queue = audioQueue
        pendingColdPrime = Task<DictationAudioCapture?, Never> {
            let info: DictationAudioCapture.StartInfo? = await withCheckedContinuation { cont in
                queue.async {
                    do { cont.resume(returning: try cap.start()) }
                    catch {
                        let ns = error as NSError
                        DictationDiagnostics.shared.log("prime cold failed: \(ns.domain) \(ns.code)")
                        cont.resume(returning: nil)
                    }
                }
            }
            guard let info else { return nil }
            let elapsedMs = Int((CACurrentMediaTime() - t0) * 1000)
            let adopted: Bool = await MainActor.run { [weak self] in
                guard let self, self.pendingColdPrimeID == primeID, (self.isPrimed || self.state.isActive) else {
                    return false
                }
                self.capture = cap
                self.log("prime capture cold ms=\(elapsedMs) hz=\(info.sampleRate) ch=\(info.channels)")
                return true
            }
            if !adopted {
                queue.async { _ = cap.stop() }
                return nil
            }
            return cap
        }
        schedulePrimeExpiry()
    }

    /// A chord arrived (or the key was released as a non-tap): drop the primed audio.
    func discardPrimed() {
        guard isPrimed else { return }
        log("prime discarded")
        isPrimed = false
        primeExpiry?.cancel()
        primeExpiry = nil
        pendingColdPrimeID = nil
        pendingColdPrime?.cancel()
        pendingColdPrime = nil
        if let cap = capture {
            let keep = (cap === standbyCapture) && standbyEnabled && canKeepStandby() && !WebMicTracker.shared.webCapturing
            cap.discardUtterance(keepStandby: keep)
            capture = nil
            if keep { resetStandbyIdleTimer() }
        }
    }

    func start(source: String = "unknown") {
        log("start requested source=\(source) engine=\(DictationEngineConfig.effectiveKind(engineConfig).rawValue)")
        guard !state.isActive, !isTranscribing else { return }
        pttStarted = source == "push-to-talk"
        if usesHTTP { noteDictationUse() }
        sessionTapped()
        if isPrimed {
            if capture != nil {
                isPrimed = false
                primeExpiry?.cancel()
                primeExpiry = nil
                pendingColdPrimeID = nil
                pendingColdPrime = nil
                _ = state.begin(onDeviceAvailable: true, authorized: true)
                sessionBegan()
                log("listening (promoted prime)")
                startPreviewLoop()
                return
            }
            if let pending = pendingColdPrime {
                isPrimed = false
                primeExpiry?.cancel()
                primeExpiry = nil
                state.markRequestingPermission()
                Task { @MainActor [weak self] in
                    let started = await pending.value
                    guard let self else { return }
                    self.pendingColdPrime = nil
                    self.pendingColdPrimeID = nil
                    guard self.state.phase == .requestingPermission else {
                        if let started { self.audioQueue.async { _ = started.stop() } }
                        return
                    }
                    guard let started else {
                        self.state.fail("Could not start audio capture")
                        self.sessionEnded(text: nil, error: .micUnavailable, detail: "capture-start")
                        self.onNotify?("Could not start audio capture", .error)
                        return
                    }
                    self.capture = started
                    _ = self.state.begin(onDeviceAvailable: true, authorized: true)
                    self.sessionBegan()
                    self.log("listening (promoted cold prime)")
                    self.startPreviewLoop()
                }
                return
            }
            isPrimed = false
            primeExpiry?.cancel()
            primeExpiry = nil
        }
        if usesHTTP {
            // Instant 0 ms arm for direct triggers (Waybar mic tap, Option+Shift+X, Caps Lock) when standby is warm.
            if hasRecordPermission(), let standby = standbyCapture, !WebMicTracker.shared.webCapturing,
               let armed = standby.beginUtterance() {
                capture = standby
                _ = state.begin(onDeviceAvailable: true, authorized: true)
                sessionBegan()
                resetStandbyIdleTimer()
                log("listening (warm instant preRollMs=\(armed.preRollMs))")
                startPreviewLoop()
                return
            }
            state.markRequestingPermission()
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted: Bool = self.hasRecordPermission()
                    ? true
                    : await Self.withTimeout(seconds: 8, fallback: false) { await AVAudioApplication.requestRecordPermission() }
                self.log("permissions mic=\(granted)")
                guard self.state.phase == .requestingPermission else { return }
                guard granted else {
                    let message = self.state.fail(.microphoneDenied)
                    self.sessionEnded(text: nil, error: .micUnavailable, detail: "mic-denied")
                    self.onNotify?(message, .error)
                    return
                }
                let cap = self.makeCapture()
                let queue = self.audioQueue
                let started: Bool = await withCheckedContinuation { cont in
                    queue.async {
                        do { _ = try cap.start(); cont.resume(returning: true) }
                        catch {
                            let ns = error as NSError
                            DictationDiagnostics.shared.log("capture start failed: \(ns.domain) \(ns.code)")
                            cont.resume(returning: false)
                        }
                    }
                }
                guard self.state.phase == .requestingPermission else {
                    if started { queue.async { _ = cap.stop() } }
                    return
                }
                guard started else {
                    self.state.fail("Could not start audio capture")
                    self.sessionEnded(text: nil, error: .micUnavailable, detail: "capture-start")
                    self.onNotify?("Could not start audio capture", .error)
                    return
                }
                self.capture = cap
                _ = self.state.begin(onDeviceAvailable: true, authorized: true)
                self.sessionBegan()
                self.log("listening (http engine)")
                self.startPreviewLoop()
            }
            return
        }
        state.markRequestingPermission()
        log("start speechStatus=\(SFSpeechRecognizer.authorizationStatus().rawValue) micStatus=\(AVAudioApplication.shared.recordPermission.rawValue) guidedAccess=\(UIAccessibility.isGuidedAccessEnabled)")
        // Immediate, unmistakable feedback: the overlay and red-ish mic appear on tap,
        // before any permission prompt or recognizer work.
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Ask for permissions FIRST. Previously an unsupported on-device recognizer
            // returned before any prompt, so the user was never asked and nothing happened.
            let speechAuth = await Self.withTimeout(seconds: 8, fallback: DictationPreflight.SpeechAuth.notDetermined) {
                await Self.requestSpeechAuthorization()
            }
            let micGranted = speechAuth == .authorized
                ? await Self.withTimeout(seconds: 8, fallback: false) { await AVAudioApplication.requestRecordPermission() }
                : false
            self.log("permissions speech=\(speechAuth) mic=\(micGranted)")
            guard self.state.phase == .requestingPermission else { self.log("aborted: phase changed during permissions"); return }
            let recognizer = Self.resolveOnDeviceRecognizer()
            let fallback = recognizer ?? SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer()
            if let failure = DictationPreflight.evaluate(
                speech: speechAuth,
                microphoneGranted: micGranted,
                recognizerExists: fallback != nil,
                supportsOnDevice: recognizer != nil
            ) {
                self.log("preflight failed: \(failure) onDevice=\(recognizer != nil) recognizerExists=\(fallback != nil)")
                let message = self.state.fail(failure)
                self.sessionEnded(text: nil, error: .micUnavailable, detail: "preflight")
                self.onNotify?(message, .error)
                return
            }
            _ = self.state.begin(onDeviceAvailable: true, authorized: true)
            self.sessionBegan()
            self.log("listening locale=\(recognizer?.locale.identifier ?? "-")")
            if let recognizer { self.beginRecognition(with: recognizer) }
        }
    }

    private static func resolveOnDeviceRecognizer() -> SFSpeechRecognizer? {
        var candidates: [SFSpeechRecognizer?] = [SFSpeechRecognizer(locale: .current), SFSpeechRecognizer()]
        for identifier in Locale.preferredLanguages {
            candidates.append(SFSpeechRecognizer(locale: Locale(identifier: identifier)))
        }
        candidates.append(SFSpeechRecognizer(locale: Locale(identifier: "en-US")))
        for case let candidate? in candidates where candidate.isAvailable && candidate.supportsOnDeviceRecognition {
            return candidate
        }
        return nil
    }

    /// Races `operation` against a timeout so a suppressed system prompt (for example under
    /// Guided Access) can never leave dictation stuck in the requesting state.
    private static func withTimeout<T: Sendable>(seconds: Double, fallback: T, _ operation: @escaping @Sendable () async -> T) async -> T {
        await withTaskGroup(of: T.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return fallback
            }
            let first = await group.next() ?? fallback
            group.cancelAll()
            return first
        }
    }

    private static func requestSpeechAuthorization() async -> DictationPreflight.SpeechAuth {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                switch status {
                case .authorized: continuation.resume(returning: .authorized)
                case .denied: continuation.resume(returning: .denied)
                case .restricted: continuation.resume(returning: .restricted)
                case .notDetermined: continuation.resume(returning: .notDetermined)
                @unknown default: continuation.resume(returning: .denied)
                }
            }
        }
    }

    func stopAndCommit(explicitFinal: String? = nil) {
        log("stop phase=\(state.phase)")
        pttStarted = false
        if state.isActive { sessionStopping(partial: state.partialTranscript) }
        if capture != nil, explicitFinal == nil {
            guard !isTranscribing else { return }
            finishHTTPDictation()
            return
        }
        tearDownAudio()
        var next = state
        let committed = next.finish(finalText: explicitFinal)
        state = next
        if let text = committed {
            sessionEnded(text: text, error: .none)
            onCommitText?(text)
        } else {
            sessionEnded(text: nil, error: .other)
        }
    }

    // Session hooks: personal builds time each session (counts and milliseconds only); public builds keep nothing.
    private func sessionTapped() {
    }
    private func sessionBegan() {
    }
    private func sessionStopping(partial: String) {
    }
    /// The session is over: personal builds emit its event once, then reset the tracker.
    private func sessionEnded(text: String?, error: DictationEnd, detail: String? = nil) {
    }

    func cancel() {
        stopPreviewLoop()
        if isPrimed, !state.isActive { discardPrimed(); return }
        discardPrimed()
        if let cap = capture {
            let keep = (cap === standbyCapture) && standbyEnabled && canKeepStandby() && !WebMicTracker.shared.webCapturing
            cap.discardUtterance(keepStandby: keep)
            capture = nil
            if keep { resetStandbyIdleTimer() }
        }
        isTranscribing = false
        tearDownAudio()
        cancelStateCleanly()
    }

    /// Live transcript while recording: every ~450ms, if enough new audio arrived and no request is
    /// in flight, post the audio so far and show the words. Stale replies are dropped by generation.
    private func startPreviewLoop() {
        guard let config = engineConfig, config.endpoint != nil else { return }
        preview.begin()
        previewTask?.cancel()
        previewTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(DictationPreviewScheduler.interval * 1_000_000_000))
                guard !Task.isCancelled, let self, let capture = self.capture else { return }
                let audio = capture.snapshot()
                guard let token = self.preview.next(sampleCount: audio.samples.count),
                      let request = DictationHTTPTranscriber.request(wav: audio.wav(), config: config,
                                                                     endpoint: self.previewEndpoint(config)) else { continue }
                Task { @MainActor [weak self] in
                    var text: String?
                    if let (data, response) = try? await URLSession.shared.data(for: request),
                       (response as? HTTPURLResponse)?.statusCode == 200 {
                        text = DictationHTTPTranscriber.parse(data)
                    }
                    guard let self, let shown = self.preview.complete(token: token, text: text) else { return }
                    self.state.receivePartial(shown)
                }
            }
        }
    }

    /// The server that answered the last clip, while it is still configured: live previews follow a fallback in use.
    private var answeringEndpoint: URL?
    private func previewEndpoint(_ config: DictationEngineConfig) -> URL? {
        answeringEndpoint.flatMap { config.endpoints.contains($0) ? $0 : nil } ?? config.endpoint
    }

    private func stopPreviewLoop() {
        previewTask?.cancel()
        previewTask = nil
        preview.stop()
    }

    /// Chord during a hold: drops primed audio, or cancels a dictation this hold started.
    func cancelPushToTalk() {
        if isPrimed { discardPrimed(); return }
        if pttStarted { cancel() }
    }

    /// Test seam: puts controller into `.listening` with a seeded capture & partial transcript.
    func seedListeningCaptureForTesting(_ cap: DictationAudioCapture?, partial: String = "") {
        capture = cap
        var next = state
        _ = next.begin(onDeviceAvailable: true, authorized: true)
        if !partial.isEmpty { next.receivePartial(partial) }
        state = next
    }

    /// Cleanly cancels `state` via value assignment so `didSet` fires cleanly outside `willSet`.
    private func cancelStateCleanly() {
        var next = state
        next.cancel()
        state = next
    }

    /// Records the post-release tail, then posts the full t=0 clip to the configured server.
    func finishHTTPDictation() {
        guard let config = engineConfig else {
            isTranscribing = false
            stopPreviewLoop()
            cancelStateCleanly()
            return
        }
        isTranscribing = true
        stopPreviewLoop()
        if state.partialTranscript.isEmpty {
            var next = state
            next.receivePartial("Transcribing…")
            state = next
        }
        let tail = postReleaseTailOverride ?? Self.postReleaseTail
        let transport = httpTransport
        Task { @MainActor [weak self] in
            guard let self else { return }
            if tail > 0 {
                try? await Task.sleep(nanoseconds: UInt64(tail * 1_000_000_000))
            }
            guard let cap = self.capture else {
                self.isTranscribing = false
                self.cancelStateCleanly()
                return
            }
            let keepWarm = (cap === self.standbyCapture) && self.standbyEnabled && self.canKeepStandby() && !WebMicTracker.shared.webCapturing
            let stopT0 = CACurrentMediaTime()
            let audio = cap.finishUtterance(keepStandby: keepWarm)
            let stopMs = Int((CACurrentMediaTime() - stopT0) * 1000)
            self.capture = nil
            if keepWarm {
                self.resetStandbyIdleTimer()
            } else {
                self.warmStandbyIfEligible(reason: "post-cold")
            }
            self.log("captured seconds=\(String(format: "%.2f", audio.duration)) peak=\(String(format: "%.3f", audio.peak)) stopMs=\(stopMs) warm=\(keepWarm)")
            guard audio.duration >= 0.3, audio.peak > 0.004 else {
                self.isTranscribing = false
                self.cancelStateCleanly()
                self.sessionEnded(text: nil, error: .other)
                self.onNotify?("No speech detected", .warning)
                return
            }
            let started = Date()
            let outcome: DictationFailover.Outcome
            do {
                // Primary endpoint, then each `dictation.fallbackEndpoints` entry while a server is unreachable or 5xx.
                outcome = try await DictationFailover.send(wav: audio.wav(), config: config, transport: transport, attempt: { endpoint, result in
                    Task { @MainActor [weak self] in self?.log("transcribe \(endpoint.host ?? "?") \(result)") }
                })
            } catch {
                outcome = .unreachable(attempts: 0)
            }
            self.log("transcribe ms=\(Int(Date().timeIntervalSince(started) * 1000))")
            guard self.isTranscribing else { return } // cancelled meanwhile
            self.isTranscribing = false
            switch outcome {
            case .notConfigured:
                self.cancelStateCleanly()
                self.sessionEnded(text: nil, error: .other, detail: "no-endpoint")
                self.onNotify?("Dictation endpoint is not configured", .error)
            case .answered(let data, let code, let endpoint):
                if (200..<300).contains(code), let text = DictationHTTPTranscriber.parse(data) {
                    self.answeringEndpoint = endpoint
                    var next = self.state
                    let committed = next.finish(finalText: text)
                    self.state = next
                    if let committed {
                        self.log("commit chars=\(committed.count)")
                        self.sessionEnded(text: committed, error: .none)
                        self.onCommitText?(committed)
                    } else {
                        self.sessionEnded(text: nil, error: .other)
                    }
                } else {
                    self.cancelStateCleanly()
                    self.sessionEnded(text: nil, error: .other, detail: "server-\(code)")
                    self.onNotify?(code == 0 || (200..<300).contains(code) ? "No speech detected" : "Dictation server error \(code)", .warning)
                }
            case .unreachable:
                self.answeringEndpoint = nil
                self.cancelStateCleanly()
                self.sessionEnded(text: nil, error: .other, detail: "unreachable")
                self.onNotify?("Dictation server unreachable. Check dictation.endpointURL and Tailscale", .error)
            }
        }
    }

    /// The audio policy the on-device engine took the session with, while it holds the microphone (pages muted).
    private var onDeviceAudio: DictationAudioPolicy?
    private static let onDeviceHolder: AnyHashable = "on-device-dictation"

    private func beginRecognition(with speech: SFSpeechRecognizer) {
        tearDownAudio()
        audioEngine = AVAudioEngine()
        recognizer = speech

        do {
            onDeviceAudio = try DictationAudioSession.enter(Self.onDeviceHolder)
        } catch {
            log("audio session error: \((error as NSError).domain) \((error as NSError).code)")
            state.fail("Microphone unavailable")
            onNotify?("Microphone unavailable", .error)
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        log("audio format hz=\(format.sampleRate) ch=\(format.channelCount) category=\(AVAudioSession.sharedInstance().category.rawValue)")
        guard format.channelCount > 0, format.sampleRate > 0 else {
            tearDownAudio()
            state.fail("Microphone input unavailable")
            onNotify?("Microphone input unavailable", .warning)
            return
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }
        hasInputTap = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            log("engine start error: \((error as NSError).domain) \((error as NSError).code)")
            tearDownAudio()
            state.fail("Could not start audio capture")
            onNotify?("Could not start audio capture", .error)
            return
        }

        recognitionTask = speech.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.state.isListening else { return }
                if let result {
                    let transcript = result.bestTranscription.formattedString
                    self.state.receivePartial(transcript)
                    if result.isFinal {
                        self.stopAndCommit(explicitFinal: transcript)
                        return
                    }
                }
                if let error {
                    let nsError = error as NSError
                    self.log("recognizer error: \(nsError.domain) \(nsError.code)")
                    // Cancellation (code 216/203) during manual stop is expected.
                    if nsError.domain == "kAFAssistantErrorDomain", [203, 216].contains(nsError.code) {
                        return
                    }
                    self.tearDownAudio()
                    let fallback = self.state.finish()
                    if let fallback {
                        self.onCommitText?(fallback)
                    } else {
                        let message = nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1110
                            ? "No speech detected"
                            : "Dictation stopped"
                        self.state.fail(message)
                        self.onNotify?(message, .warning)
                    }
                }
            }
        }
    }

    private func tearDownAudio() {
        if hasInputTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        if let policy = onDeviceAudio {
            onDeviceAudio = nil
            DictationAudioSession.leave(Self.onDeviceHolder, startedWith: policy)
        }
    }
}

/// Monitors `GCKeyboard.coalesced` globally for hardware dictation hotkeys
/// (Right Option tap, Control tap, and Caps Lock) so taps work reliably even when
/// `WKWebView` or UIKit swallows or cancels bare modifier `UIPress` sequences.
@MainActor final class HardwareDictationMonitor {
    static let shared = HardwareDictationMonitor()

    struct Handlers {
        var activeHotkey: @MainActor () -> DictationHotkey?
        var onTrigger: @MainActor (DictationHotkey, TimeInterval) -> Void
        var onRightOptionChanged: (@MainActor (Bool) -> Void)?
        var onAnyKeyDown: (@MainActor () -> Bool)?
        var onPushToTalk: (@MainActor (PushToTalkEvent) -> Void)?
    }

    private let observeSystem: Bool
    private var installedInputID: ObjectIdentifier?
    private var handlers: Handlers?
    private var machine = HardwareDictationKeyMachine()
    private var holdTask: Task<Void, Never>?

    init(observeSystem: Bool = true) {
        self.observeSystem = observeSystem
        guard observeSystem else { return }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(reattach), name: .GCKeyboardDidConnect, object: nil)
        center.addObserver(self, selector: #selector(handleDisconnectOrResign), name: .GCKeyboardDidDisconnect, object: nil)
        center.addObserver(self, selector: #selector(reattach), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(reattach), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(handleDisconnectOrResign), name: UIApplication.willResignActiveNotification, object: nil)
    }

    func install(handlers: Handlers) {
        self.handlers = handlers
        if observeSystem {
            attachIfNeeded(force: true)
        }
    }

    func reset() { resetMachine() }

    private func resetMachine() {
        holdTask?.cancel()
        machine.reset()
        deliverPushToTalk()
    }

    func processKeyEvent(
        code: UIKeyboardHIDUsage,
        pressed: Bool,
        at timestamp: TimeInterval,
        otherModifiersHeld: Bool
    ) {
        if DictationDiagnostics.verbose, code == .keyboardRightAlt || code == .keyboardCapsLock || code == .keyboardLeftControl || code == .keyboardRightControl {
            DictationDiagnostics.shared.log("gckeyboard code=\(code.rawValue) pressed=\(pressed) handlersInstalled=\(handlers != nil)")
        }
        if code == .keyboardRightAlt {
            handlers?.onRightOptionChanged?(pressed)
        }
        if pressed, handlers?.onAnyKeyDown?() == true {
            resetMachine()
            return
        }
        guard let activeHotkey = handlers?.activeHotkey() else {
            resetMachine()
            return
        }
        let triggered = machine.handleKeyEvent(
            code: code,
            pressed: pressed,
            at: timestamp,
            activeHotkey: activeHotkey,
            otherModifiersHeld: otherModifiersHeld
        )
        deliverPushToTalk()
        if let triggered {
            DictationDiagnostics.shared.log("tap-toggle hotkey=\(triggered)")
            handlers?.onTrigger(triggered, timestamp)
        } else if pressed, machine.pttCandidate == code {
            scheduleHoldTimer(for: code)
        }
    }

    private func deliverPushToTalk() {
        guard let event = machine.takePushToTalkEvent() else { return }
        let name: String
        switch event {
        case .prime: name = "ptt-prime"
        case .start: name = "ptt-start"
        case .stop: name = "ptt-release-stop"
        case .cancel: name = "chord-cancelled"
        }
        DictationDiagnostics.shared.log(name)
        handlers?.onPushToTalk?(event)
    }

    private func scheduleHoldTimer(for code: UIKeyboardHIDUsage) {
        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(HardwareDictationKeyMachine.holdThreshold * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            if self.machine.holdTimerFired(for: code) { self.deliverPushToTalk() }
        }
    }

    @objc private func reattach() {
        attachIfNeeded(force: false)
    }

    @objc private func handleDisconnectOrResign() {
        resetMachine()
        handlers?.onRightOptionChanged?(false)
        attachIfNeeded(force: false)
    }

    private var loggedNoKeyboard = false
    func attachIfNeeded(force: Bool = false) {
        guard let input = GCKeyboard.coalesced?.keyboardInput else {
            if installedInputID != nil || !loggedNoKeyboard {
                DictationDiagnostics.shared.log("gckeyboard attach: no coalesced keyboard (force=\(force) guidedAccess=\(UIAccessibility.isGuidedAccessEnabled))")
            }
            loggedNoKeyboard = true
            installedInputID = nil
            return
        }
        let id = ObjectIdentifier(input)
        if !force && installedInputID == id && input.keyChangedHandler != nil { return }
        installedInputID = id
        loggedNoKeyboard = false
        DictationDiagnostics.shared.log("gckeyboard attached force=\(force) guidedAccess=\(UIAccessibility.isGuidedAccessEnabled)")

        input.keyChangedHandler = { [weak self] keyboard, _, keyCode, pressed in
            let now = CACurrentMediaTime()
            let usage = Self.hidUsage(for: keyCode)
            let otherModifiersHeld = Self.otherModifiersHeld(for: keyCode, on: keyboard)
            Self.deliverOnMain {
                self?.processKeyEvent(
                    code: usage,
                    pressed: pressed,
                    at: now,
                    otherModifiersHeld: otherModifiersHeld
                )
            }
        }

        // Keep per-button Caps Lock delivery wired as a safety belt; shared trigger
        // deduplication ensures a single press never fires twice.
        input.button(forKeyCode: .capsLock)?.pressedChangedHandler = { [weak self, weak input] _, _, pressed in
            guard pressed else { return }
            let now = CACurrentMediaTime()
            let otherModifiersHeld = input.map { Self.otherModifiersHeld(for: .capsLock, on: $0) } ?? false
            Self.deliverOnMain {
                self?.processKeyEvent(
                    code: .keyboardCapsLock,
                    pressed: true,
                    at: now,
                    otherModifiersHeld: otherModifiersHeld
                )
            }
        }
    }

    private nonisolated static func deliverOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { work() }
        }
    }

    private nonisolated static func hidUsage(for keyCode: GCKeyCode) -> UIKeyboardHIDUsage {
        if keyCode == .rightAlt { return .keyboardRightAlt }
        if keyCode == .leftAlt { return .keyboardLeftAlt }
        if keyCode == .leftControl { return .keyboardLeftControl }
        if keyCode == .rightControl { return .keyboardRightControl }
        if keyCode == .capsLock { return .keyboardCapsLock }
        return UIKeyboardHIDUsage(rawValue: keyCode.rawValue) ?? .keyboardErrorUndefined
    }

    private nonisolated static func otherModifiersHeld(for keyCode: GCKeyCode, on keyboard: GCKeyboardInput) -> Bool {
        let modifiers: [GCKeyCode] = [
            .leftAlt, .rightAlt,
            .leftControl, .rightControl,
            .leftShift, .rightShift,
            .leftGUI, .rightGUI
        ]
        for modifier in modifiers where modifier != keyCode {
            if keyboard.button(forKeyCode: modifier)?.isPressed == true {
                return true
            }
        }
        return false
    }
}

struct DictationIndicatorView: View {
    static let minHitWidth: CGFloat = 36
    static let minHitHeight: CGFloat = 28
    let theme: Theme
    let listening: Bool
    var requestingPermission = false
    let toggle: () -> Void

    var body: some View {
        Button(action: {
            DictationDiagnostics.shared.log("waybar-mic-tap")
            toggle()
        }) {
            HStack(spacing: 4) {
                if listening {
                    Circle()
                        .fill(Color(theme.err))
                        .frame(width: 6, height: 6)
                        .transition(.opacity)
                }
                BarIcon(glyph: BarGlyph.mic, color: listening ? theme.err : (requestingPermission ? theme.warn : theme.fgMuted))
            }
            .padding(.horizontal, 6)
            .frame(minWidth: DictationIndicatorView.minHitWidth, minHeight: DictationIndicatorView.minHitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(listening ? StockMotion.fadeIn : StockMotion.fadeOut, value: listening)
        .hoverEffectDisabled(true)
        .accessibilityLabel(listening ? "Voice dictation active" : "Voice dictation")
        .accessibilityValue(listening ? "Listening" : (requestingPermission ? "Starting" : "Off"))
        .accessibilityIdentifier(listening ? "waybar-dictation-indicator" : "waybar-mic-button")
    }
}

struct DictationOverlayBar: View {
    let theme: Theme
    let transcript: String
    var starting = false
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color(theme.err))
                .frame(width: 6, height: 6)
            Text(transcript.isEmpty ? (starting ? "Starting dictation…" : "Listening…") : transcript)
                .foregroundStyle(Color(transcript.isEmpty ? theme.fgMuted : theme.fg))
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 8)
            Button("Stop (Esc)", action: stop)
                .foregroundStyle(Color(theme.accent))
                .hoverEffectDisabled(true)
        }
        .font(StockAppearance.font(size: 11, weight: .regular))
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color(theme.surface), ignoresSafeAreaEdges: [])
        .overlay {
            Rectangle().strokeBorder(Color(theme.err), lineWidth: ShellGeometry.borderWidth)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("dictation-live-overlay")
    }
}

/// How a dictation session ended.
enum DictationEnd { case none, cancelled, micUnavailable, other }

