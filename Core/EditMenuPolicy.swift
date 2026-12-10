import UIKit

/// iPadOS floats a "Paste | Speak | Look Up | Writing Tools" callout over text it thinks is editable. Omarchy has no
/// such callout: the Terminal and the remote display never show one (their copy and paste are the keyboard's), and web
/// pages keep their own edit menu without Speak, Look Up and Writing Tools. One place decides what each surface keeps.
enum EditMenuPolicy {
    enum Surface: Sendable { case terminal, remoteDisplay, webPage }

    /// The menu groups each surface strips from an edit (context) menu. Web pages keep AutoFill so Password AutoFill
    /// still fills login fields. Writing Tools has no menu group: `writingToolsBehavior = .none` and refusing its
    /// `showWritingTools:` action take it out.
    static func removedMenus(for surface: Surface) -> [UIMenu.Identifier] {
        switch surface {
        case .terminal, .remoteDisplay:
            return [.standardEdit, .replace, .format, .speech, .lookup, .share, .learn, .autoFill]
        case .webPage:
            return [.speech, .lookup]
        }
    }

    /// The selectors a callout offers that are not edit actions of the page's own: Speak, Look Up, Define, Share,
    /// Translate, Writing Tools, AutoFill from the camera and the like (UIKit's are underscore-prefixed).
    static let calloutWords = ["speak", "lookup", "define", "share", "translate", "writingtools", "autofill",
                               "capturetext", "promptforreplace", "replace", "learn", "textstyle", "transliterate"]

    static let standardEditActions: Set<String> = ["copy:", "paste:", "cut:", "select:", "selectAll:", "delete:",
                                                   "pasteAndMatchStyle:", "pasteAndGo:", "pasteAndSearch:"]

    /// Whether `surface` refuses `selector` when the edit menu asks (a sender that is not a key or menu-bar command).
    /// A `UICommand` sender is the hardware keyboard or the menu bar: Cmd+C / V / X / A stay with the surface's own
    /// handling. On a web page only the callout extras are refused; its Copy and Paste stay.
    static func refuses(_ selector: String, on surface: Surface, fromCommand: Bool) -> Bool {
        if fromCommand { return false }
        let lowered = selector.lowercased()
        switch surface {
        case .terminal, .remoteDisplay:
            return standardEditActions.contains(selector) || selector.hasPrefix("_")
                || calloutWords.contains { lowered.contains($0) }
        case .webPage:
            return webPageWords.contains { lowered.contains($0) }
        }
    }

    /// What a web page's callout loses: Speak, Look Up (with Define and Translate) and Writing Tools.
    static let webPageWords = ["speak", "lookup", "define", "translate", "writingtools"]

    /// Stops the Xpra page from offering a selection, the long-press callout or the tap-to-paste pill.
    static let remoteDisplayCSS = "html, body, canvas, #screen, .window, .windowhead { -webkit-touch-callout: none !important; -webkit-user-select: none !important; user-select: none !important; }"

    static let remoteDisplayStyleScript = """
    (() => {
      const install = () => {
        if (document.getElementById('opad-no-callout')) return;
        const style = document.createElement('style');
        style.id = 'opad-no-callout';
        style.textContent = \(String(reflecting: remoteDisplayCSS));
        (document.head || document.documentElement).appendChild(style);
      };
      if (document.documentElement) install(); else document.addEventListener('DOMContentLoaded', install);
      document.addEventListener('DOMContentLoaded', install);
    })();
    """
}
