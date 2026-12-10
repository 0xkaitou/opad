import Foundation

/// A web page's microphone capture, as WebKit reports it (`WKWebView.microphoneCaptureState`).
enum WebMicState: String, Codable, Equatable, Sendable {
    case none, active, muted
}

/// How dictation sets up the shared audio session. A page that is capturing (a voice call in a web tile) owns
/// playback and its own capture in the same session, so dictation must neither switch to record-only (which
/// silences the call) nor deactivate the session when it stops (which interrupts the call). Alone, dictation must not
/// switch to record-only either: that pauses a playing video or music the moment dictation starts.
enum DictationAudioPolicy: Equatable, Sendable {
    /// Nothing else is capturing: dictation has the session alone and deactivates it when done (the mic dot clears).
    case solo
    /// A web page is capturing: the call keeps the session active, and dictation shares it.
    case sharedWithWebCapture

    static func choose(webStates: [WebMicState]) -> DictationAudioPolicy {
        webStates.contains { $0 != .none } ? .sharedWithWebCapture : .solo
    }

    /// Dictating never pauses or quiets what is playing (a video in a web tile, music in another app): both policies
    /// play and record, mix with other audio and never duck it. The solo session is the warm standby's own
    /// (`.playAndRecord`, default mode, mix with others, speaker), so a cold first dictation sounds like a warm one.
    var playsBack: Bool { true }
    var ducksOthers: Bool { false }
    var mixesWithOthers: Bool { true }
    /// Never pauses other audio (a non-mixable session would).
    var pausesOtherAudio: Bool { !mixesWithOthers }
    var deactivatesOnStop: Bool { self == .solo }
    /// The default mode, never measurement (which lowers playback) nor voice chat (whose echo cancellation and gain
    /// control would change what dictation hears).
    var measurementMode: Bool { false }
    /// Bluetooth hands-free only while a call needs it; dictating alone keeps headphones in stereo (A2DP).
    var allowsBluetoothHandsFree: Bool { self == .sharedWithWebCapture }
}

/// Mutes every page that is capturing while dictation holds the microphone, and gives back exactly what it muted.
///
/// Holders are tokens (the prime capture, the HTTP capture, the on-device engine); the pages stay muted while any
/// holder remains, so prime -> promote -> stop and overlapping starts mute once and unmute once. A page the user
/// had already muted, or that was not capturing, is never touched.
struct WebMicMuter<ID: Hashable> {
    private(set) var holders: Set<AnyHashable> = []
    private(set) var mutedByDictation: Set<ID> = []
    /// Pages whose `.muted` WebKit has confirmed since we asked. A page we muted but WebKit still reports live
    /// (its KVO lands 0.3-0.4 s later) is a pending mute, not a page the user unmuted.
    private(set) var confirmed: Set<ID> = []
    /// Pages given back while their mute was still pending: a late `.muted` report is undone, not kept.
    private(set) var lateRestore: [ID: TimeInterval] = [:]
    /// How long after a release a late `.muted` report is still ours to undo.
    static var lateWindow: TimeInterval { 3 }

    var isHolding: Bool { !holders.isEmpty }

    /// A holder takes the microphone. Returns the pages to mute now.
    mutating func acquire(_ holder: AnyHashable, states: [ID: WebMicState]) -> [ID] {
        holders.insert(holder)
        lateRestore = [:]
        return muteActive(states)
    }

    /// A holder lets go. When the last one does, returns the pages to unmute: every page this muter muted that
    /// still captures, whether WebKit has reported it muted yet or not. A page whose mute was confirmed and that is
    /// live again was unmuted by the user, and is left alone.
    mutating func release(_ holder: AnyHashable, states: [ID: WebMicState], at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [ID] {
        guard holders.remove(holder) != nil, holders.isEmpty else { return [] }
        var back: [ID] = []
        for id in mutedByDictation {
            switch states[id] ?? .none {
            case .none: continue
            case .muted: back.append(id)
            case .active:
                guard !confirmed.contains(id) else { continue }
                // The mute is still in flight: ask for live now, and undo the `.muted` report if it lands after.
                back.append(id)
                lateRestore[id] = now + Self.lateWindow
            }
        }
        mutedByDictation = []
        confirmed = []
        return back
    }

    /// A page's capture changed. Returns the state to ask WebKit for, if any: while dictation holds the mic, a page
    /// that starts capturing is muted too; after a release, a late `.muted` for a page given back is undone.
    mutating func changed(_ id: ID, to state: WebMicState, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> WebMicState? {
        switch state {
        case .none:
            mutedByDictation.remove(id); confirmed.remove(id); lateRestore[id] = nil
            return nil
        case .active:
            lateRestore[id] = nil
            // The user unmuted it during dictation (or it started fresh): while holding, it is muted again.
            guard isHolding else { mutedByDictation.remove(id); confirmed.remove(id); return nil }
            mutedByDictation.insert(id)
            confirmed.remove(id)
            return .muted
        case .muted:
            if isHolding {
                if mutedByDictation.contains(id) { confirmed.insert(id) }
                return nil
            }
            guard let deadline = lateRestore.removeValue(forKey: id), now <= deadline else { return nil }
            return .active
        }
    }

    /// A page went away.
    mutating func forget(_ id: ID) { mutedByDictation.remove(id); confirmed.remove(id); lateRestore[id] = nil }

    private mutating func muteActive(_ states: [ID: WebMicState]) -> [ID] {
        let fresh = states.filter { $0.value == .active && !mutedByDictation.contains($0.key) }.map(\.key)
        mutedByDictation.formUnion(fresh)
        return fresh
    }
}

/// The bar's web-microphone indicator: shown only while a page is capturing.
enum WebMicIndicator: Equatable, Sendable {
    /// A page is capturing and can be heard.
    case live
    /// Every capturing page is muted because dictation holds the microphone.
    case mutedByDictation
    /// Every capturing page is muted, by the page or the user.
    case muted

    static func look(states: [WebMicState], dictationMuted: Bool) -> WebMicIndicator? {
        let capturing = states.filter { $0 != .none }
        guard !capturing.isEmpty else { return nil }
        if capturing.contains(.active) { return .live }
        return dictationMuted ? .mutedByDictation : .muted
    }
}
