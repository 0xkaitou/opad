import UIKit

/// R24f f-N4: the modifiers a key press runs with. UIKit's own flags on a plain (non-modifier) key are the truth: in a
/// zero-gap chord storm GCKeyboard still reported ⌥ or ⇧ down from the chord before, and a modifier UIKit never saw go
/// down was trusted, so "1" ran as ⌥1, "," as ⌥, (Settings) and ⌥K as ⌥⇧K (swap). GCKeyboard can no longer add a
/// modifier to a plain key; it only tells left from right ⌥ once UIKit says ⌥ is down. A modifier key's own press (a
/// bare ⌥ or ⌃ tap, the Right Option leader) still merges GCKeyboard, which is the only place a swallowed one shows.
enum PressModifiers {
    static let relevant: UIKeyModifierFlags = [.alternate, .shift, .command, .control]

    static func flags(uikit: UIKeyModifierFlags, gc: UIKeyModifierFlags, modifierKey: Bool) -> UIKeyModifierFlags {
        let base = uikit.intersection(relevant)
        return modifierKey ? base.union(gc.intersection(relevant)) : base
    }

    /// Whether the press runs as a Right Option chord.
    static func rightOption(uikit: UIKeyModifierFlags, rightDown: Bool, modifierKey: Bool) -> Bool {
        guard modifierKey || uikit.contains(.alternate) else { return false }
        return rightDown
    }
}
