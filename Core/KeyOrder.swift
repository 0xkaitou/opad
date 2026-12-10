import Foundation

/// R24g n-NEW-P0-1 / f-N4: a shell chord (⌥W, ⌥K, ⌥J…) runs the moment its press reaches the window, but the plain keys
/// typed just before it are still in UIKit's text-input queue and land in the editor a moment later. ⌥W then wrote the
/// Notes text without them (they landed in a closed tile), and ⌥K moved the keys to the terminal or dropped them.
///
/// The shell counts the text keys it hands UIKit for the Notes editor (`sent`) and the edits the editor reports
/// (`arrived`). A chord admitted while some are still owed waits in `queue`; so does every key after it, in order, until
/// the editor caught up (or `timeout` passed, so a key that makes no edit never holds the keyboard up for long).
struct KeyOrder<Item> {
    static var timeout: TimeInterval { 0.25 }
    /// r24o P0-3: a 3 MB note's editor takes each key well after UIKit was handed it (its text input round trip, not a
    /// main-thread stall the heartbeat sees), so 0.25 s wrote off keys still on their way and ⌥W closed the note
    /// without its tail. Keys for a big note are waited on this long.
    /// Batch B P0-1: at load 6 the 1.0 s wait still wrote off the last 16 keys of a 160-key burst before ⌥W ran, so the
    /// close saved the note without them. Keys owed to a big note are now waited on 3 s from the last sign of life.
    static var bigNoteTimeout: TimeInterval { 3.0 }
    /// How long the debt now owed is waited on (set by the last `sent`).
    private(set) var patience: TimeInterval = KeyOrder.timeout
    private(set) var pending = 0
    /// R24i n-NEW-P0-1: the last time a key was sent or an edit arrived. The timeout runs from here, so a backlog that
    /// is still draining (keys arriving) is never written off; only one where nothing moved for `timeout` is.
    private(set) var lastActivity: TimeInterval?
    private(set) var queue: [Item] = []

    var holding: Bool { !queue.isEmpty }

    /// A text key went on to UIKit for the editor. R24h P0-1: a debt already past `timeout` is written off first, so
    /// one key that never arrived can't leave the debt stale (and the barrier off) for the rest of the session.
    mutating func sent(at now: TimeInterval, patience: TimeInterval = KeyOrder.timeout, to sink: Sink? = nil) {
        writeOffStale(at: now)
        self.patience = pending > 0 ? max(self.patience, patience) : patience
        lastActivity = now
        pending += 1
        if let sink { owed[sink, default: 0] += 1 }
        if lastBeat == nil { lastBeat = now }
    }

    /// R24h P0-1: what is owed past `timeout` will not arrive; forget it.
    mutating func writeOffStale(at now: TimeInterval) {
        guard pending > 0, let lastActivity, now - lastActivity >= patience else { return }
        pending = 0
        owed = [:]
        self.lastActivity = nil
        lastBeat = nil
    }

    /// Batch B r4: where a counted key went. A page's keydown report and the Notes editor's edit pay off only their own
    /// debt; a page report (or a note edit nobody typed) never counts as a key the note still owes, so a chord no longer
    /// runs while the note's keys are still on their way (it closed the note on half the burst).
    enum Sink: Hashable { case notes, page }
    private(set) var owed: [Sink: Int] = [:]

    /// R24m k-N1: how late a heartbeat may come before the gap counts as a stall, not quiet.
    static var stallGap: TimeInterval { 0.12 }
    private(set) var lastBeat: TimeInterval?

    /// R24m k-N1: the shell's heartbeat while keys are owed (and before each key or chord). A big note's editor can stall
    /// the main thread for half a second mid-burst; keys typed meanwhile are still in UIKit's queue, so a stall is not
    /// quiet and must not write the debt off. A beat that comes `stallGap` late restarts the timeout.
    mutating func beat(at now: TimeInterval) {
        guard pending > 0 else { lastBeat = nil; return }
        if let lastBeat, now - lastBeat > Self.stallGap {
            // Batch B r4: the stall restarts the wait and nothing more. r3 also stretched a big note's patience up to 6 s,
            // so a chord after a burst waited seconds past the last key; each key that lands restarts the wait anyway.
            lastActivity = max(lastActivity ?? now, now)
        }
        lastBeat = now
    }

    /// The editor took one edit (`now` restarts the timeout while the backlog drains). With a `sink`, only a key sent
    /// there is paid off; an arrival from a sink owed nothing is ignored (false).
    @discardableResult
    mutating func arrived(at now: TimeInterval? = nil, from sink: Sink? = nil) -> Bool {
        if let sink {
            guard let owing = owed[sink], owing > 0 else { return false }
            owed[sink] = owing - 1
        }
        pending = max(0, pending - 1)
        if pending == 0 { lastActivity = nil; lastBeat = nil; owed = [:] } else if let now { lastActivity = now }
        return true
    }

    /// Nothing owed, or nothing moved (no key sent, no edit arrived) for `timeout`.
    func settled(at now: TimeInterval) -> Bool {
        guard pending > 0, let lastActivity else { return true }
        return now - lastActivity >= patience
    }

    /// A chord wants to run: true when it may run now; otherwise it is queued behind what is owed.
    mutating func admitChord(_ item: Item, at now: TimeInterval) -> Bool {
        writeOffStale(at: now)
        if queue.isEmpty && settled(at: now) { return true }
        queue.append(item)
        return false
    }

    /// A text key: it goes on to UIKit unless chords are waiting, then it waits behind them (true = goes on now).
    mutating func admitText(_ item: Item) -> Bool {
        if queue.isEmpty { return true }
        queue.append(item)
        return false
    }

    /// Everything queued, in order, once settled (a timed-out debt is written off). Empty while still waiting.
    mutating func release(at now: TimeInterval) -> [Item] {
        guard !queue.isEmpty, settled(at: now) else { return [] }
        pending = 0
        owed = [:]
        lastActivity = nil
        lastBeat = nil
        defer { queue = [] }
        return queue
    }

    /// R24h P0-2: items a replay could not deliver yet (the tile they follow has not mounted); they go back in front,
    /// so keys typed meanwhile stay behind them.
    mutating func requeue(_ items: [Item]) {
        queue = items + queue
    }

    /// R24i t NEW-3: a key that must wait behind something the queue does not show (page keys still being replayed).
    mutating func hold(_ item: Item) {
        queue.append(item)
    }

    /// Clears the queue when it holds exactly `item` and nothing else (true = cleared).
    mutating func dropIfOnly(_ item: Item) -> Bool where Item: Equatable {
        guard queue == [item] else { return false }
        queue = []
        return true
    }

    /// R24h P0-1 / P1-1: only a key that will change the editor's text is owed. Backspace with nothing before the caret
    /// (and nothing selected), any key in a read-only editor, and ⌥ keys (a dead key composes nothing yet) are not.
    static func owesEdit(hid: Int, alternate: Bool, editable: Bool, selection: NSRange) -> Bool {
        guard editable, !alternate else { return false }
        if hid == 0x2A { return selection.location > 0 || selection.length > 0 }
        return true
    }

    /// HID usages that type text in an editor: letters, digits, Return, Backspace, Tab, Space and punctuation (not Esc).
    static func isTextKey(hid: Int, command: Bool, control: Bool) -> Bool {
        guard !command, !control else { return false }
        return (0x04...0x38).contains(hid) && hid != 0x29
    }
}

/// R24g f-N4: each Notes or terminal tile registers how to take the keys synchronously. A focus chord moves first
/// responder inside the same key press instead of waiting for SwiftUI's next `updateUIView` and a 50 ms retry; a Notes
/// tile the shell closes is frozen (no more edits) before it leaves.
final class TileResponders {
    struct Entry {
        let token: UUID
        let claim: () -> Bool
        let freeze: (() -> Void)?
        /// R24l w-M1: whether the tile's view holds the keyboard now.
        let holds: (() -> Bool)?
    }
    private(set) var entries: [UUID: Entry] = [:]

    /// Returns a token; `unregister` with a stale token (an older view of the same tile) does nothing.
    @discardableResult
    func register(_ tile: UUID, claim: @escaping () -> Bool, freeze: (() -> Void)? = nil,
                  holds: (() -> Bool)? = nil) -> UUID {
        let token = UUID()
        entries[tile] = Entry(token: token, claim: claim, freeze: freeze, holds: holds)
        return token
    }

    func unregister(_ tile: UUID, token: UUID) {
        if entries[tile]?.token == token { entries[tile] = nil }
    }

    /// The tile takes first responder now. False when it has no registered view or the view could not take it.
    @discardableResult
    func claimNow(_ tile: UUID) -> Bool { entries[tile]?.claim() ?? false }

    func freeze(_ tile: UUID) { entries[tile]?.freeze?() }

    /// R24l w-M1: a tile other than `except` whose view holds the keyboard.
    func holder(except: UUID) -> UUID? {
        entries.first { $0.key != except && $0.value.holds?() == true }?.key
    }
}

/// R24g f-N1: the plain text of a key typed right after an ⌥ dead-key chord: any accent UIKit composed into it is
/// taken off ("ô" → "o", "ˆf" → "f"); a key that is not a letter keeps its own text.
enum DeadKeyText {
    static let accents: Set<Character> = ["ˆ", "¨", "´", "˜", "`", "^", "~"]

    /// R24h: the key's text carries a pending dead-key accent (a leading accent mark, or a combining mark).
    static func composed(_ characters: String) -> Bool {
        if characters.count > 1, let first = characters.first, accents.contains(first) { return true }
        return characters.decomposedStringWithCanonicalMapping.unicodeScalars.contains { (0x0300...0x036F).contains($0.value) }
    }

    static func plain(_ characters: String, ignoringModifiers: String) -> String? {
        var text = characters
        if text.count > 1, let first = text.first, accents.contains(first) { text.removeFirst() }
        let stripped = String(String.UnicodeScalarView(text.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
            !(0x0300...0x036F).contains($0.value)
        }))
        if !stripped.isEmpty, !(stripped.count == 1 && accents.contains(stripped.first!)) { return stripped }
        return ignoringModifiers.isEmpty ? nil : ignoringModifiers
    }
}

/// R24h P0-2: held text replayed after a chord that moved focus waits for the tile it now belongs to. A Notes, terminal
/// or web tile that has not mounted (registered with TileResponders) yet would otherwise leave the keys with the
/// previous first responder (the terminal), never where the user was typing.
enum HeldReplay {
    static let wait: TimeInterval = 2.0
    /// Batch B P0-1/P0-2: a 3 MB note reopened (⌥O) or switched to under load can take longer than `wait` to mount and
    /// claim the keyboard. Giving up then sent the held keys by the tile route while no editor held the keyboard, and a
    /// whole line (T031: 160 keys and Return) was lost. A Notes target is waited on this long instead.
    static let notesWait: TimeInterval = 8.0
    static let step: TimeInterval = 0.02

    enum Step: Equatable { case deliver, wait, giveUp }

    /// `registers`: the target is a kind that registers a keyboard claim (Notes, terminal, web).
    static func step(registers: Bool, claimed: Bool, waited: TimeInterval, limit: TimeInterval = wait) -> Step {
        if !registers || claimed { return .deliver }
        return waited < limit ? .wait : .giveUp
    }
}

/// R24h P0-3/4/5: what the shell does with the key right after an ⌥ dead-key chord (⌥E/I/U/N/`). UIKit's keyboard
/// layout keeps the accent pending until the next key press and composes it into that key's text ("ö", "¨\r", "¨\t",
/// "¨" + 0x08). A key that comes through with no accent passes on to UIKit untouched, so a page sees its own keydown;
/// one that carries the accent is performed plainly by the shell.
enum DeadKeyFollow: Equatable {
    case passThrough
    case text(String)
    case newline
    case tab
    case backspace

    /// R24i f-P0-1: in the terminal ⌫ is always the shell's own: its press carries no accent, and SwiftTerm, still
    /// holding the accent as marked text, gave it to UIKit, which only cancelled the accent (no DEL reached the shell).
    static func action(hid: Int, characters: String, ignoringModifiers: String, terminal: Bool = false) -> DeadKeyFollow {
        if terminal, hid == 0x2A { return .backspace }
        guard KeyOrder<Int>.isTextKey(hid: hid, command: false, control: false),
              DeadKeyText.composed(characters) else { return .passThrough }
        switch hid {
        case 0x28: return .newline
        case 0x2B: return .tab
        case 0x2A: return .backspace
        default:
            guard let text = DeadKeyText.plain(characters, ignoringModifiers: ignoringModifiers) else { return .passThrough }
            return .text(text)
        }
    }
}

/// R24h P0-8: Tab and Shift+Tab in a chrome field (address bar, Find, Filter) never reach UIKit's focus navigation,
/// which moved the keyboard to another tile's responder while the web tile still looked focused.
enum ChromeTabTrap {
    static func traps(hid: Int, command: Bool, control: Bool, alternate: Bool) -> Bool {
        hid == 0x2B && !command && !control && !alternate
    }
}

/// R24h P0-3/P0-4: a key the shell performs in a web page goes through the page's own keydown, keypress, beforeinput,
/// input and keyup, so a page's key filter still applies, a focused body still sees the key, Return submits a form and
/// Backspace deletes. The script returns what happened: typed, deleted, newline, submitted, clicked, tab, prevented or none.
/// R24i f-P2-1: keyup goes to the element a Tab landed on.
enum WebKeyEmulation {
    enum Key: Equatable { case text(String), enter, tab, backspace }

    static func script(_ key: Key, shift: Bool = false) -> String {
        var name = "", code = "", kind = "", keyCode = 0
        switch key {
        case .text(let text):
            name = text; kind = "text"
            let ch = String(text.prefix(1)), upper = ch.uppercased()
            if ch.range(of: "^[A-Za-z]$", options: .regularExpression) != nil { code = "Key" + upper; keyCode = Int(upper.unicodeScalars.first!.value) }
            else if ch.range(of: "^[0-9]$", options: .regularExpression) != nil { code = "Digit" + ch; keyCode = Int(ch.unicodeScalars.first!.value) }
            else if ch == " " { code = "Space"; keyCode = 32 }
        case .enter: (name, code, kind, keyCode) = ("Enter", "Enter", "enter", 13)
        case .tab: (name, code, kind, keyCode) = ("Tab", "Tab", "tab", 9)
        case .backspace: (name, code, kind, keyCode) = ("Backspace", "Backspace", "backspace", 8)
        }
        return "(() => {"
            + "const key = \(jsString(name)), code = \(jsString(code)), kind = \(jsString(kind)), shift = \(shift), keyCode = \(keyCode);"
            + """
             let el = document.activeElement || document.body;
             while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
             const fire = (type, cancelable) => {
               const e = new KeyboardEvent(type, { key, code, shiftKey: shift, bubbles: true, cancelable, composed: true });
               try {
                 Object.defineProperty(e, 'keyCode', { get: () => keyCode });
                 Object.defineProperty(e, 'which', { get: () => keyCode });
                 if (type === 'keypress') Object.defineProperty(e, 'charCode', { get: () => kind === 'text' ? key.charCodeAt(0) : (kind === 'enter' ? 13 : 0) });
               } catch (_) {}
               return el.dispatchEvent(e);
             };
             const editable = !!el && (el.isContentEditable || el.tagName === 'TEXTAREA' ||
               (el.tagName === 'INPUT' && !/^(button|submit|reset|checkbox|radio|file|image|range|color|hidden)$/i.test(el.type || 'text')));
             let done = 'prevented';
             if (fire('keydown', true)) {
               if (kind === 'tab') {
                 // R24i f-P0-2: the order a real Tab uses: fields, contenteditable and anything with an explicit
                 // tabindex >= 0; positive tabindex first (ascending), then the rest in document order. Links and buttons
                 // without a tabindex are skipped (as an iPad's Tab does); hidden, disabled and inert ones always are.
                 const sel = 'input,select,textarea,[contenteditable]:not([contenteditable="false"]),[tabindex]';
                 const rank = n => n.hasAttribute('tabindex') ? (parseInt(n.getAttribute('tabindex'), 10) || 0) : 0;
                 const usable = n => {
                   if (n.hasAttribute('tabindex') && rank(n) < 0) return false;
                   if (n.tagName === 'INPUT' && /^(hidden|button|submit|reset|image)$/i.test(n.type || '') && !n.hasAttribute('tabindex')) return false;
                   if (n.disabled || (n.closest && n.closest('fieldset[disabled],[inert],[aria-hidden="true"]'))) return false;
                   if (n.hasAttribute('contenteditable') && !n.isContentEditable) return false;
                   if (!n.getClientRects().length) return false;
                   const st = getComputedStyle(n);
                   return st.visibility !== 'hidden' && st.display !== 'none';
                 };
                 const found = Array.from(document.querySelectorAll(sel)).filter(usable)
                   .filter(n => !(n.parentElement && n.parentElement.closest('[contenteditable]:not([contenteditable="false"])')));
                 const all = found.filter(n => rank(n) > 0).sort((a, b) => rank(a) - rank(b)).concat(found.filter(n => rank(n) === 0));
                 const at = all.indexOf(el);
                 const next = !all.length ? null : at < 0 ? all[shift ? all.length - 1 : 0] : all[(at + (shift ? all.length - 1 : 1)) % all.length];
                 if (next) {
                   next.focus();
                   el = document.activeElement || el;
                   while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
                 }
                 done = 'tab';
               } else if (kind === 'backspace') {
                 done = editable && document.execCommand('delete', false) ? 'deleted' : 'none';
               } else if (!fire('keypress', true)) {
                 done = 'prevented';
               } else if (kind === 'enter') {
                 // R24i f-P0-3: Return on a focused button or link activates it, as a real Return does. R24j d-N3: only
                 // native ones; WebKit never clicks a role=button / role=link element on Return (its keydown handler acts).
                 if (el.matches && el.matches('button,a[href],input[type=submit],input[type=button],input[type=reset],input[type=image]')) {
                   el.click();
                   done = 'clicked';
                 } else if (el.tagName === 'INPUT' && el.form) {
                   if (el.form.requestSubmit) el.form.requestSubmit(); else el.form.submit();
                   done = 'submitted';
                 } else if (editable) {
                   // R24j d-N4: a textarea's Return is a line break (inputType insertLineBreak), as a native Return.
                   done = (el.isContentEditable ? document.execCommand('insertParagraph', false)
                           : (document.execCommand('insertLineBreak', false) || document.execCommand('insertText', false, '\\n'))) ? 'newline' : 'none';
                 } else done = 'none';
               } else {
                 done = editable && document.execCommand('insertText', false, key) ? 'typed' : 'none';
               }
             }
             fire('keyup', false);
             return done;
            """
            + "})()"
    }

    static func jsString(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let json = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }
}

/// R22i z NEW-3: Esc in a fullscreen workspace leaves fullscreen, unless the web tile's own address bar, Find, console
/// Filter or a popup is open: that bar takes the first Esc (the edit is cancelled), the next Esc leaves fullscreen.
enum FullscreenEscape {
    /// R22j zj-N2/N3: our own bars and popups first (z NEW-3), then the page's own open dialog, modal or select menu;
    /// only with nothing open does Esc leave fullscreen.
    static func takes(fullscreen: Bool, terminal: Bool, chromeWantsEscape: Bool, page: PageEscape = .none) -> Bool {
        fullscreen && !terminal && !chromeWantsEscape && page == .none
    }
}

/// R22j zj-N2/N3: what the page has open that Esc should reach (reported by the page hook, see escapeScript).
enum PageEscape: String, Equatable, Sendable {
    case none = "", modal, select

    /// A select menu closes on that Esc and the page may not say so (the menu is native): the next Esc is fullscreen's.
    /// A modal stays until the page reports it closed.
    func afterEscape() -> PageEscape { self == .select ? .none : self }
}

/// Batch B r3 P0-1: a caret move typed while a Notes tile is still loading (⌘↑ right after ⌥O) waits in the queue
/// with the text instead of going to a responder that is not there yet.
enum NavMove: Equatable {
    case docStart, docEnd, lineStart, lineEnd, left, right, up, down, wordLeft, wordRight

    static func of(hid: Int, command: Bool, alternate: Bool, control: Bool) -> NavMove? {
        guard !control else { return nil }
        switch hid {
        case 0x52: return command ? .docStart : .up
        case 0x51: return command ? .docEnd : .down
        case 0x50: return command ? .lineStart : alternate ? .wordLeft : .left
        case 0x4F: return command ? .lineEnd : alternate ? .wordRight : .right
        case 0x4A: return command ? .docStart : .lineStart
        case 0x4D: return command ? .docEnd : .lineEnd
        default: return nil
        }
    }
}
