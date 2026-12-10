import Foundation

/// After a wake GameController can report the attached keyboard late. Until it does, a page field focused in a web or
/// remote-display view gets iPadOS's keyboard pill; once the keyboard is seen the focused editing view must reload its
/// input views to drop it, even when the view's cached keyboard flag never changed (no GCKeyboardDidConnect: the
/// keyboard never left). One reload per wake, not one per focus or keyboard-show (R24l k-M3).
struct WakeKeyboardQuiet: Equatable {
    /// When a view looks again for a keyboard it did not see at the wake.
    static let probeDelays: [TimeInterval] = [0.25, 0.5, 1, 2, 4, 8]
    /// The probe after which a keyboard still unseen is believed gone (a real detach also posts a disconnect).
    static let believeAbsentAfter: TimeInterval = 2

    /// A wake found no keyboard and none has been seen since.
    private(set) var awaiting = false

    /// The app became active; `keyboardSeen` is GameController's answer right now.
    mutating func woke(keyboardSeen: Bool) { awaiting = !keyboardSeen }

    /// A keyboard is seen (a probe, a connect, or a keyboard-show with one attached). Whether the focused editing view
    /// reloads its input views: the cached flag flipped, or a wake was still waiting for the keyboard.
    mutating func seen(flagChanged: Bool) -> Bool {
        defer { awaiting = false }
        return flagChanged || awaiting
    }

    /// What a probe at `delay` does when the keyboard is `keyboardSeen`, while `awaiting`.
    enum Probe: Equatable { case quiet, believeAbsent, wait, done }
    func probe(at delay: TimeInterval, keyboardSeen: Bool) -> Probe {
        guard awaiting else { return .done }
        if keyboardSeen { return .quiet }
        return delay == Self.believeAbsentAfter ? .believeAbsent : .wait
    }
}
