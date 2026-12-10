import SwiftUI
import UIKit
import GameController
import WebKit

/// With a hardware keyboard attached iPadOS floats a liquid-glass "[ A ]" pill (text-input shortcuts) over any focused
/// system text input. The Terminal never shows it because it answers `inputView` with an empty view and clears the
/// assistant item; this applies the same recipe, via public UIResponder API only, to every other input.
enum HardwareKeyboardInput {
    static var attached: Bool { probe() }
    /// Test seam: whether GameController sees a keyboard right now.
    nonisolated(unsafe) static var probe: () -> Bool = { GCKeyboard.coalesced != nil }

    /// Clear the shortcut bars and accessory on `responder` (no-op without a hardware keyboard).
    @MainActor static func quiet(_ responder: UIResponder) {
        EditMenuQuiet.noWritingTools(responder)
        guard attached else { return }
        responder.inputAssistantItem.leadingBarButtonGroups = []
        responder.inputAssistantItem.trailingBarButtonGroups = []
    }

    /// The first responder in the key window, found through UIKit's public action dispatch (no view-class names).
    /// R24i t NEW-4: right after ⌥L moves from Notes into a page, the action can still reach the Notes editor though
    /// neither it nor anything inside it is first responder any more (the page's content view is); a held key replayed
    /// on that answer went into the note. A view that does not hold the first responder is no answer (callers fall back).
    @MainActor static func firstResponder() -> UIResponder? {
        FirstResponderProbe.found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.opadProbeFirstResponder(_:)), to: nil, from: nil, for: nil)
        defer { FirstResponderProbe.found = nil }
        guard let found = FirstResponderProbe.found else { return nil }
        if let view = found as? UIView, !view.holdsFirstResponder { return nil }
        return found
    }

    /// R24l k-M3: what the keyboard-show handlers call on the focused responder. This used to swap the responder's
    /// class for a dynamic subclass answering one shared empty `inputView`; iOS then never ended those text-input
    /// sessions (2816 begins against 11 ends) and re-began every old one on each focus hop, so each hop cost more than
    /// the last. Only the shortcut bars are cleared now; fields of our own (HardwareQuietTextField) still answer their
    /// own empty input view.
    @MainActor static func suppress(_ responder: UIResponder) { quiet(responder); EditMenuQuiet.noWritingTools(responder) }

    /// The first responder inside `view` (WebKit's editing view under a web view), by UIKit's public state.
    @MainActor static func descendantFirstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for subview in view.subviews {
            if let found = descendantFirstResponder(in: subview) { return found }
        }
        return nil
    }

    /// Quiet the editing view inside a web view: no shortcut bars and no Writing Tools. Returns it, or nil when nothing
    /// inside holds the keys.
    @MainActor static func quietDescendant(in view: UIView) -> UIView? {
        guard let responder = descendantFirstResponder(in: view) else { return nil }
        suppress(responder)
        responder.inputAssistantItem.leadingBarButtonGroups = []
        responder.inputAssistantItem.trailingBarButtonGroups = []
        return responder
    }
}

/// The app-side half of `EditMenuPolicy`: Writing Tools off on every web view and text input, the callout groups
/// stripped from edit menus, and the remote display's edit-menu interactions removed.
enum EditMenuQuiet {
    @MainActor static func configure(_ config: WKWebViewConfiguration) {
        config.writingToolsBehavior = .none
    }

    @MainActor static func noWritingTools(_ responder: UIResponder) {
        if let field = responder as? UITextField { field.writingToolsBehavior = .none }
        if let text = responder as? UITextView { text.writingToolsBehavior = .none }
    }

    @MainActor static func strip(_ builder: UIMenuBuilder, for surface: EditMenuPolicy.Surface) {
        for menu in EditMenuPolicy.removedMenus(for: surface) { builder.remove(menu: menu) }
    }

    /// WebKit's content view carries the UIEditMenuInteraction that floats the tap and long-press pills; the remote
    /// display has nothing to edit, so it goes. Returns how many were removed (tests).
    @MainActor @discardableResult static func removeEditMenus(in view: UIView) -> Int {
        var removed = 0
        for interaction in view.interactions where interaction is UIEditMenuInteraction {
            view.removeInteraction(interaction); removed += 1
        }
        for sub in view.subviews { removed += removeEditMenus(in: sub) }
        return removed
    }

    /// Removes UIKit's native `UIContextMenuInteraction` from `WKWebView`/`WKContentView` so right-clicking or
    /// long-pressing images and links never raises Apple's iPadOS menu over Omarchy's `WebContextMenu`.
    @MainActor @discardableResult static func removeContextMenus(in view: UIView) -> Int {
        var removed = 0
        for interaction in view.interactions where interaction is UIContextMenuInteraction {
            view.removeInteraction(interaction); removed += 1
        }
        for sub in view.subviews { removed += removeContextMenus(in: sub) }
        return removed
    }
}

private enum FirstResponderProbe { nonisolated(unsafe) static var found: UIResponder? }
private extension UIResponder {
    @objc func opadProbeFirstResponder(_ sender: Any?) { FirstResponderProbe.found = self }
}

/// A UITextField that never raises the system keyboard UI while a hardware keyboard is attached.
class HardwareQuietTextField: UITextField {
    private let hardwareInput = UIView(frame: .zero)
    override var inputView: UIView? {
        get { HardwareKeyboardInput.attached ? hardwareInput : super.inputView }
        set { super.inputView = newValue }
    }
    override var inputAccessoryView: UIView? {
        get { HardwareKeyboardInput.attached ? nil : super.inputAccessoryView }
        set { super.inputAccessoryView = newValue }
    }
    override func becomeFirstResponder() -> Bool {
        HardwareKeyboardInput.quiet(self)
        writingToolsBehavior = .none
        return super.becomeFirstResponder()
    }
    /// R24h P0-8: Tab and Shift+Tab stay in the field (the shell window traps them first; this covers any other
    /// window), so UIKit's focus navigation never hands the keys to another tile's responder.
    private static let tabTrap: [UIKeyCommand] = [UIKeyModifierFlags(), .shift].map { flags in
        let command = UIKeyCommand(input: "\t", modifierFlags: flags, action: #selector(HardwareQuietTextField.trapTab(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
    }
    override var keyCommands: [UIKeyCommand]? { (super.keyCommands ?? []) + Self.tabTrap }
    @objc func trapTab(_ sender: Any?) {}
}

extension View {
    /// SwiftUI `TextField`s: quiet whichever UIKit field takes focus while a hardware keyboard is attached.
    /// Scoped to the modifier's own window, so a mounted quiet field never reaches into another window's responder.
    func hardwareKeyboardQuiet() -> some View { modifier(HardwareKeyboardQuietModifier()) }
}

extension HardwareKeyboardInput {
    /// Whether `responder` lives in `anchor`'s window (non-view responders pass; an unwindowed anchor matches nothing).
    @MainActor static func sameWindow(_ responder: UIResponder, as anchor: UIView?) -> Bool {
        guard let view = responder as? UIView else { return true }
        guard let window = anchor?.window else { return false }
        return view.window === window
    }
}

private final class QuietAnchor { weak var view: UIView? }

private struct QuietAnchorView: UIViewRepresentable {
    let anchor: QuietAnchor
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        anchor.view = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { anchor.view = view }
}

private struct HardwareKeyboardQuietModifier: ViewModifier {
    @State private var anchor = QuietAnchor()
    func body(content: Content) -> some View {
        content
            // Batch B P2 (Product Law 4): no Writing Tools / Apple Intelligence pill on any settings or panel field.
            .writingToolsBehavior(.disabled)
            .background(QuietAnchorView(anchor: anchor))
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
                .merge(with: NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification))) { _ in
                guard HardwareKeyboardInput.attached, let responder = HardwareKeyboardInput.firstResponder(),
                      HardwareKeyboardInput.sameWindow(responder, as: anchor.view) else { return }
                // R24l k-M3: no reloadInputViews here. A reload on every keyboard-show began a fresh text-input session
                // iOS never ended, so each later focus hop cost more; the cleared bars apply from the next show.
                HardwareKeyboardInput.suppress(responder)
            }
    }
}
