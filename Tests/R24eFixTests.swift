import XCTest
import CoreGraphics

/// R24e: chrome-field refocus and single select-all, the downward-first TUI / pop-out cascade with a whole-window
/// titlebar test, Notes' live-text sync, and the stale ⌥ guard settled by UIKit's own flags.
final class R24eFixTests: XCTestCase {

    // MARK: f-N1: the open chrome field takes the keyboard back

    func testRefocusTargetsTheFieldLastTypedInWhileOpen() {
        XCTAssertEqual(ChromeRefocus.target(last: .find, addressOpen: false, findOpen: true, filterOpen: false), .find)
        XCTAssertEqual(ChromeRefocus.target(last: .filter, addressOpen: false, findOpen: true, filterOpen: true), .filter)
        XCTAssertEqual(ChromeRefocus.target(last: .address, addressOpen: true, findOpen: true, filterOpen: false), .address)
        XCTAssertEqual(ChromeRefocus.target(last: .filter, addressOpen: false, findOpen: true, filterOpen: false), .find,
                       "a closed console hands over to the open Find")
        XCTAssertEqual(ChromeRefocus.target(last: nil, addressOpen: true, findOpen: false, filterOpen: false), .address)
        XCTAssertNil(ChromeRefocus.target(last: nil, addressOpen: false, findOpen: false, filterOpen: true),
                     "a console whose Filter was never focused claims nothing")
    }

    func testRefocusNeverStealsAndWaitsForTheLock() {
        func claims(current: Bool = true, panel: Bool = false, locked: Bool = false, saver: Bool = false, page: Bool = false,
                    target: ChromeField? = .find) -> Bool {
            ChromeRefocus.claims(current: current, panelOpen: panel, locked: locked, saverActive: saver, pageOwnsKeyboard: page, target: target)
        }
        XCTAssertTrue(claims())
        XCTAssertFalse(claims(current: false))
        XCTAssertFalse(claims(panel: true), "Omarchy Menu still up")
        XCTAssertFalse(claims(locked: true))
        XCTAssertFalse(claims(saver: true))
        XCTAssertFalse(claims(page: true), "a click into the page with Find open keeps the page")
        XCTAssertFalse(claims(target: nil))
    }

    // MARK: f-N2: one select-all per focus session

    func testSelectAllOncePerSession() {
        let once = SelectAllOnce()
        XCTAssertTrue(once.take(1))
        XCTAssertFalse(once.take(1), "a second begin, the focus retry or a re-created field in the same ⌘L")
        XCTAssertTrue(once.take(2), "the next ⌘L selects again")
        let typedFirst = SelectAllOnce()
        typedFirst.typed(3)
        XCTAssertFalse(typedFirst.take(3), "a late select after the first key would wipe it")
    }

    // MARK: t-P1-1: down and right first; a new window never covers an older titlebar

    func testCascadeTriesDownTheDiagonalBeforeUp() {
        let offsets = FloatingLayout.cascadeOffsets
        let firstUp = try! XCTUnwrap(offsets.firstIndex { $0 < 0 })
        XCTAssertTrue(offsets[..<firstUp].allSatisfy { $0 >= 0 })
        XCTAssertEqual(Array(offsets[..<firstUp]), Array(0...(FloatingLayout.cascadeSlots * 3)))
        XCTAssertEqual(offsets[firstUp], -1, "then up, nearest first")
        XCTAssertEqual(FloatingLayout.downRightFirst(count: 6, from: 72, origin: 0), [2, 3, 4, 5, 6, 1, 0])
        XCTAssertEqual(FloatingLayout.downRightFirst(count: 3, from: 0, origin: 0), [0, 1, 2, 3])
        XCTAssertEqual(FloatingLayout.downRightFirst(count: 3, from: 900, origin: 0), [3, 2, 1, 0])
    }

    func testCoversTitlebarUsesTheWholeNewWindow() {
        let lower = CGRect(x: 100, y: 321, width: 500, height: 400)
        XCTAssertTrue(TUIFloatRule.coversTitlebar(lower, of: CGRect(x: 100, y: 285, width: 500, height: 400)),
                      "a window one step up covers the bar below it with its body")
        XCTAssertTrue(TUIFloatRule.coversTitlebar(lower, of: CGRect(x: 0, y: 100, width: 900, height: 700)), "a tall body over the bar")
        XCTAssertFalse(TUIFloatRule.coversTitlebar(lower, of: CGRect(x: 136, y: 357, width: 500, height: 400)), "one step down is clear")
        XCTAssertFalse(TUIFloatRule.coversTitlebar(lower, of: CGRect(x: 640, y: 285, width: 300, height: 400)), "side by side")
        XCTAssertFalse(TUIFloatRule.coversTitlebar(lower, of: CGRect(x: 100, y: 760, width: 500, height: 100)), "below it")
    }

    /// The tester's (a): four cascaded terminals, then btop, htop and About.
    func testTUIsOnBusyFloatingWorkspaceLeaveEveryTitlebarReachable() throws {
        let area = CGRect(x: 0, y: 0, width: 1366, height: 1300)
        for order in [["org.omarchy.btop", "org.omarchy.htop", "org.omarchy.fastfetch"],
                      ["org.omarchy.fastfetch", "org.omarchy.btop", "org.omarchy.htop"]] {
            var placed = (0..<4).map { FloatingLayout.openFrame(in: area, cascadeIndex: $0) }
            for app in order {
                let frame = try XCTUnwrap(TUIFloatRule.frame(for: app, fontSize: 13, in: area, avoiding: placed))
                XCTAssertFalse(placed.contains { TUIFloatRule.coversTitlebar($0, of: frame) }, "\(app) at \(frame) hides a bar in \(placed)")
                placed.append(frame)
            }
        }
    }

    /// The tester's (b): seven pop-outs in a row, each from the spot the BSP refills. Full-height pop-outs cannot all
    /// keep a clear bar; each hides the least it can and never repeats a frame.
    func testSuccessivePopoutsNeverHideAnEarlierTitlebar() {
        let area = CGRect(x: 0, y: 0, width: 1366, height: 1000)
        let spot = CGRect(x: 683, y: 0, width: 683, height: 1000)
        var frames: [CGRect] = []
        for n in 0..<7 {
            let frame = FloatingLayout.freeSlot(for: FloatingLayout.floatedFrame(from: spot, in: area, cascadeIndex: n),
                                                avoiding: frames, in: area, covers: TUIFloatRule.coversTitlebar)
            let inPlace = FloatingLayout.floatedFrame(from: spot, in: area, cascadeIndex: n)
            let hidden = { (f: CGRect) in frames.reduce(CGFloat(0)) { $0 + FloatingLayout.hiddenBar(of: $1, by: f) } }
            XCTAssertFalse(frames.contains(frame), "pop-out \(n + 1) repeats a frame")
            XCTAssertLessThanOrEqual(hidden(frame), hidden(inPlace), "pop-out \(n + 1) at \(frame)")
            if n == 1 { XCTAssertEqual(hidden(frame), 0, "room below for the second") }
            frames.append(frame)
        }
    }

    // MARK: f-N3: Notes never writes a stale copy over the live editor

    func testStaleBindingNeverOverwritesTheEditor() {
        var pushed: [String] = []
        for text in ["W", "Wa", "Wa0", "Wa0x", "Wa0xy", "Wa0xyz", "Wa0xyz."] { pushed = NotesTextSync.remember(text, in: pushed) }
        XCTAssertFalse(NotesTextSync.overwrites(editor: "Wa0xyz.", binding: "Wa0xy", pushed: pushed), "a focus-change pass with a stale copy")
        XCTAssertTrue(NotesTextSync.overwrites(editor: "Wa0xyz.", binding: "# Other note\n", pushed: pushed), "a switched note loads")
        XCTAssertFalse(NotesTextSync.overwrites(editor: "same", binding: "same", pushed: []))
        XCTAssertEqual(NotesTextSync.remember("x", in: Array(repeating: "a", count: 40)).count, NotesTextSync.memory)
    }

    func testFlushWritesTheLiveEditorText() throws {
        let buffers = NotesBuffers()
        let tile = UUID()
        var live = "draft z."
        buffers.attach(tile) { live }
        buffers.edited(tile, noteID: "n", content: "draft ")
        var disk: [String: String] = [:]
        XCTAssertTrue(buffers.flush(tile) { disk[$0] = $1 })
        XCTAssertEqual(disk["n"], "draft z.", "keys the SwiftUI copy had not caught up to")
        XCTAssertTrue(buffers.takeWritten(tile, noteID: "n", content: "draft z."))
        live = "more"
        XCTAssertFalse(buffers.flush(tile) { disk[$0] = $1 }, "nothing edited since: no write")
        buffers.detach(tile)
        XCTAssertNil(buffers.liveText(tile))
    }

    // MARK: f-N4: UIKit's own flags settle a stale GCKeyboard ⌥

    func testPlainKeyWithoutAltReleasesAStaleAlt() {
        var guardState = StaleModifierGuard<Int>()
        let left = 1, right = 2
        guardState.uikit(left, down: true)
        XCTAssertTrue(guardState.trusts(left, gcPressed: true), "⌥ held for ⌥K")
        guardState.uikitPress(flagsLack: [left, right]) // "2" arrives with no ⌥ in UIKit's flags; its key-up is in flight
        XCTAssertFalse(guardState.trusts(left, gcPressed: true), "the digit is a digit, not ⌥2")
        guardState.uikit(left, down: true)
        XCTAssertTrue(guardState.trusts(left, gcPressed: true), "the next real ⌥ press counts again")
    }

    func testSwallowedLeaderAndHeldChordsStillTrusted() {
        var guardState = StaleModifierGuard<Int>()
        // A right-⌥ leader the GCKeyboard monitor swallowed: UIKit never saw it go down.
        guardState.uikitPress(flagsLack: [1, 2])
        XCTAssertTrue(guardState.trusts(2, gcPressed: true))
        // f-2 still holds: UIKit saw the key-up, GCKeyboard lags.
        guardState.uikit(1, down: true)
        guardState.uikit(1, down: false)
        XCTAssertFalse(guardState.trusts(1, gcPressed: true))
        XCTAssertFalse(guardState.trusts(1, gcPressed: false))
        XCTAssertTrue(guardState.trusts(1, gcPressed: true), "GCKeyboard caught up, a new press counts")
    }
}
