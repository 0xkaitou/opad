import AVFoundation
import Combine
import WebKit

/// Every live web view's microphone capture, the bar's indicator, and dictation's auto-mute.
///
/// Web views register while they are in a window (`TileWebView.micTile`); each is watched with KVO on
/// `microphoneCaptureState`. Dictation takes and releases the microphone through `acquire` / `release` with a
/// holder token per capture, and `WebMicMuter` decides which pages to mute and give back.
@MainActor final class WebMicTracker: ObservableObject {
    static let shared = WebMicTracker()

    private struct Entry {
        weak var view: WKWebView?
        var tile: UUID
        var observation: NSKeyValueObservation?
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var muter = WebMicMuter<ObjectIdentifier>()

    /// Capture state per registered web view.
    private(set) var states: [ObjectIdentifier: WebMicState] = [:] { didSet { announce() } }
    private(set) var indicator: WebMicIndicator? { didSet { announce() } }

    /// The values change at once; the change notice goes out on the next main-loop turn. `unregister` runs while
    /// SwiftUI dismantles a tile, and publishing inside that update is an exclusivity trap (a crash).
    private var announcing = false
    private func announce() {
        guard !announcing else { return }
        announcing = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.announcing = false
            self.objectWillChange.send()
        }
    }

    /// Test seam: how a page is muted or unmuted (WebKit by default).
    var setState: (WKWebView, WebMicState) -> Void = { view, state in
        view.setMicrophoneCaptureState(state == .muted ? .muted : .active, completionHandler: nil)
    }
    /// Test seam: reads a page's capture state (WebKit by default).
    var readState: (WKWebView) -> WebMicState = { WebMicTracker.state(of: $0.microphoneCaptureState) }

    nonisolated static func state(of capture: WKMediaCaptureState) -> WebMicState {
        switch capture {
        case .active: return .active
        case .muted: return .muted
        default: return .none
        }
    }

    /// A page is capturing (live or muted): dictation must share the audio session with it.
    var webCapturing: Bool { states.values.contains { $0 != .none } }
    var audioPolicy: DictationAudioPolicy { DictationAudioPolicy.choose(webStates: Array(states.values)) }
    var dictationHolds: Bool { muter.isHolding }

    /// Capture state per tile (the strongest of its views: active over muted over none).
    var tileStates: [UUID: WebMicState] {
        var out: [UUID: WebMicState] = [:]
        for (key, entry) in entries {
            let state = states[key] ?? .none
            let old = out[entry.tile] ?? .none
            out[entry.tile] = old == .active || state == .none ? old : state
        }
        return out
    }

    /// The tile to focus from the bar: a live one first, else a muted one.
    var capturingTile: UUID? {
        let tiles = tileStates
        return tiles.first { $0.value == .active }?.key ?? tiles.first { $0.value == .muted }?.key
    }

    func register(_ view: WKWebView, tile: UUID) {
        let key = ObjectIdentifier(view)
        if let existing = entries[key], existing.tile == tile, existing.view === view { return }
        entries[key]?.observation?.invalidate()
        var entry = Entry(view: view, tile: tile)
        entry.observation = view.observe(\.microphoneCaptureState, options: [.new]) { [weak self] view, _ in
            let state = WebMicTracker.state(of: view.microphoneCaptureState)
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.update(ObjectIdentifier(view), to: state) }
            } else {
                DispatchQueue.main.async { self?.update(ObjectIdentifier(view), to: state) }
            }
        }
        entries[key] = entry
        update(key, to: readState(view))
    }

    func unregister(_ view: WKWebView) {
        let key = ObjectIdentifier(view)
        guard let entry = entries.removeValue(forKey: key) else { return }
        entry.observation?.invalidate()
        muter.forget(key)
        states.removeValue(forKey: key)
        refreshIndicator()
    }

    /// A page's capture changed (KVO, or a test).
    func update(_ key: ObjectIdentifier, to state: WebMicState) {
        guard let view = entries[key]?.view else { states.removeValue(forKey: key); refreshIndicator(); return }
        if states[key] != state { states[key] = state }
        if let ask = muter.changed(key, to: state) { setState(view, ask) }
        refreshIndicator()
    }

    /// Dictation takes the microphone: every live page is muted (once, however many holders).
    func acquire(_ holder: AnyHashable) {
        prune()
        for key in muter.acquire(holder, states: states) {
            if let view = entries[key]?.view { setState(view, .muted) }
        }
        refreshIndicator()
    }

    /// Dictation lets go: when the last holder does, the pages it muted are live again.
    func release(_ holder: AnyHashable) {
        prune()
        for key in muter.release(holder, states: states) {
            if let view = entries[key]?.view { setState(view, .active) }
        }
        refreshIndicator()
    }

    /// Calls `acquire` / `release` from code that is not main-actor isolated (the capture object).
    nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work); return }
        nonisolated(unsafe) let later = work
        DispatchQueue.main.async { MainActor.assumeIsolated { later() } }
    }

    private func prune() {
        for (key, entry) in entries where entry.view == nil {
            entries.removeValue(forKey: key)
            muter.forget(key)
            states.removeValue(forKey: key)
        }
    }

    private func refreshIndicator() {
        let look = WebMicIndicator.look(states: Array(states.values), dictationMuted: muter.isHolding && !muter.mutedByDictation.isEmpty)
        if indicator != look { indicator = look }
    }

    /// Tests: forget everything.
    func reset() {
        for entry in entries.values { entry.observation?.invalidate() }
        entries = [:]; states = [:]; muter = WebMicMuter(); indicator = nil
    }
}

extension DictationAudioPolicy {
    var category: AVAudioSession.Category { playsBack ? .playAndRecord : .record }
    var mode: AVAudioSession.Mode { measurementMode ? .measurement : .default }
    var options: AVAudioSession.CategoryOptions {
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker]
        if mixesWithOthers { options.insert(.mixWithOthers) }
        if ducksOthers { options.insert(.duckOthers) }
        if allowsBluetoothHandsFree { options.insert(.allowBluetoothHFP) }
        return options
    }
}

/// Dictation's side of the shared audio session: mute live pages, pick the policy, and hand both back when done.
@MainActor enum DictationAudioSession {
    /// Test seam: applies a policy to the audio session (AVAudioSession by default).
    static var apply: (DictationAudioPolicy) throws -> Void = { policy in
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(policy.category, mode: policy.mode, options: policy.options)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }
    /// Test seam: deactivates the audio session (only when nothing else needs it).
    static var deactivate: () -> Void = {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    /// Test seam: activates the non-ducking standby audio session for instant-start HTTP dictation.
    /// Uses `.playAndRecord` with `.mixWithOthers` + `.defaultToSpeaker` (no `.duckOthers`, no `.allowBluetoothHFP`)
    /// so playback (YouTube, Spotify, WebKit audio) stays full-volume and Bluetooth headphones stay in A2DP stereo.
    nonisolated(unsafe) static var applyStandby: () throws -> Void = {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)
    }

    /// Configures the audio session for warm standby (no page muted; never blocks waiting on the main thread).
    nonisolated static func prepareStandbyFromAnyThread() throws {
        try applyStandby()
    }

    /// Releases the warm standby audio session if no active dictation or web capture still needs it.
    nonisolated static func leaveStandbyFromAnyThread() {
        WebMicTracker.onMain {
            let tracker = WebMicTracker.shared
            if !tracker.webCapturing, !tracker.dictationHolds { deactivate() }
        }
    }

    /// A holder takes the microphone: live pages are muted, and the session is set up to share with them if any
    /// page is capturing. Returns the policy to hand back to `leave`.
    @discardableResult
    static func enter(_ holder: AnyHashable) throws -> DictationAudioPolicy {
        let policy = try prepare(holder)
        hold(holder)
        return policy
    }

    /// R24o: the session half of `enter`: set up for the holder, no page muted yet. The capture mutes the pages
    /// (`hold`) only once the microphone's input format reads; a format read that stalls or fails never leaves a call
    /// muted.
    static func prepare(_ holder: AnyHashable) throws -> DictationAudioPolicy {
        let policy = WebMicTracker.shared.audioPolicy
        do { try apply(policy) } catch { leave(holder, startedWith: policy); throw error }
        return policy
    }

    /// R24o: the mute half of `enter`: live pages are muted for the holder.
    static func hold(_ holder: AnyHashable) { WebMicTracker.shared.acquire(holder) }

    /// A holder lets go: the pages it muted come back, and the session is deactivated only if dictation had it
    /// alone and no page is capturing now (deactivating would interrupt a call).
    static func leave(_ holder: AnyHashable, startedWith policy: DictationAudioPolicy) {
        let tracker = WebMicTracker.shared
        tracker.release(holder)
        if policy.deactivatesOnStop, tracker.audioPolicy.deactivatesOnStop, !tracker.dictationHolds { deactivate() }
    }

    /// The same, for the capture object (not main-actor isolated; its callers run on the main thread).
    nonisolated static func prepareFromAnyThread(_ holder: AnyHashable) throws -> DictationAudioPolicy {
        guard Thread.isMainThread else {
            // The cold start on the audio queue: the solo policy, the same session the main-thread path sets up.
            let solo = DictationAudioPolicy.solo
            try AVAudioSession.sharedInstance().setCategory(solo.category, mode: solo.mode, options: solo.options)
            try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
            return solo
        }
        return try MainActor.assumeIsolated { try prepare(holder) }
    }

    nonisolated static func holdFromAnyThread(_ holder: AnyHashable) {
        if Thread.isMainThread { MainActor.assumeIsolated { hold(holder) } } else { WebMicTracker.onMain { hold(holder) } }
    }

    nonisolated static func leaveFromAnyThread(_ holder: AnyHashable, startedWith policy: DictationAudioPolicy) {
        WebMicTracker.onMain { leave(holder, startedWith: policy) }
    }
}
