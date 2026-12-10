import XCTest
import CoreGraphics
import Foundation

/// R24d: Notes close-then-reopen flush, web keyboard reclaim, popout dividers, stale ⌥, TUI and pop-out cascade.
final class R24dFixTests: XCTestCase {
    private let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

    // MARK: n-NEW-1

    func testNotesBufferWritesOnCloseAndTileSkipsItsLateFlush() {
        let buffers = NotesBuffers()
        let tile = UUID()
        var disk: [String: String] = ["n1": "old"]
        buffers.edited(tile, noteID: "n1", content: "Z1-a")
        XCTAssertTrue(buffers.flush(tile) { id, text in disk[id] = text })
        XCTAssertEqual(disk["n1"], "Z1-a", "written before the tile is removed")
        XCTAssertFalse(buffers.flush(tile) { _, _ in XCTFail("nothing left to write") })
        // The old tile's onDisappear flush sees that exact text already went out, and does not write it again.
        XCTAssertTrue(buffers.takeWritten(tile, noteID: "n1", content: "Z1-a"))
        XCTAssertFalse(buffers.takeWritten(tile, noteID: "n1", content: "Z1-a"))
    }

    func testNotesBufferTracksOnlyUnsavedText() {
        let buffers = NotesBuffers()
        let a = UUID(), b = UUID()
        buffers.edited(a, noteID: "n1", content: "x")
        buffers.edited(b, noteID: "n2", content: "y")
        buffers.saved(a)
        var writes: [String] = []
        buffers.flushAll { id, _ in writes.append(id) }
        XCTAssertEqual(writes, ["n2"])
        buffers.edited(a, noteID: "", content: "no note yet")
        XCTAssertNil(buffers.dirty[a])
        XCTAssertFalse(buffers.takeWritten(b, noteID: "n2", content: "changed since"), "newer text still saves")
    }

    func testFailedWriteStaysPending() {
        struct Boom: Error {}
        let buffers = NotesBuffers()
        let tile = UUID()
        buffers.edited(tile, noteID: "n1", content: "keep")
        XCTAssertFalse(buffers.flush(tile) { _, _ in throw Boom() })
        XCTAssertEqual(buffers.dirty[tile]?.content, "keep")
    }

    // MARK: f-1 / t-N2

    func testWebClaimsKeyboardOnlyWhenNothingElseWantsIt() {
        XCTAssertTrue(WebKeyboardFocus.claims(current: true, panelOpen: false, chromeOpen: false, locked: false, saverActive: false, ownsKeyboard: false))
        XCTAssertFalse(WebKeyboardFocus.claims(current: false, panelOpen: false, chromeOpen: false, locked: false, saverActive: false, ownsKeyboard: false))
        XCTAssertFalse(WebKeyboardFocus.claims(current: true, panelOpen: true, chromeOpen: false, locked: false, saverActive: false, ownsKeyboard: false))
        XCTAssertFalse(WebKeyboardFocus.claims(current: true, panelOpen: false, chromeOpen: true, locked: false, saverActive: false, ownsKeyboard: false),
                       "the address bar or Find bar keeps the keyboard")
        XCTAssertFalse(WebKeyboardFocus.claims(current: true, panelOpen: false, chromeOpen: false, locked: true, saverActive: false, ownsKeyboard: false))
        XCTAssertFalse(WebKeyboardFocus.claims(current: true, panelOpen: false, chromeOpen: false, locked: false, saverActive: true, ownsKeyboard: false))
        XCTAssertFalse(WebKeyboardFocus.claims(current: true, panelOpen: false, chromeOpen: false, locked: false, saverActive: false, ownsKeyboard: true),
                       "a focused page field is left alone")
    }

    // MARK: t-N1

    func testDividersComeFromTiledTilesOnlyAndSitUnderPopouts() throws {
        var space = Workspace()
        for _ in 0..<3 { _ = space.add(Tile(kind: .terminal), in: area) }
        let ids = try XCTUnwrap(space.root).tiles.map(\.id)
        XCTAssertEqual(space.tiledDividers(in: area).count, 2)
        XCTAssertTrue(space.popOut(ids[2], in: area))
        XCTAssertEqual(try XCTUnwrap(space.root).dividers(in: area).count, 2, "the BSP still holds the popped tile")
        XCTAssertEqual(space.tiledDividers(in: area).count, 1, "its old split leaves no handle")
        XCTAssertTrue(space.popOut(ids[1], in: area))
        XCTAssertTrue(space.tiledDividers(in: area).isEmpty)
        XCTAssertLessThan(PopoutLayer.dividerZ, PopoutLayer.baseZ)
        XCTAssertGreaterThan(PopoutLayer.dividerZ, 0, "still above the tiles")
    }

    // MARK: f-2

    func testStaleGCOptionAfterUIKitKeyUpIsIgnored() {
        var guardState = StaleModifierGuard<String>()
        XCTAssertTrue(guardState.trusts("alt", gcPressed: true), "a ⌥ UIKit never saw (monitor swallowed it) is trusted")
        guardState.uikit("alt", down: true)
        XCTAssertTrue(guardState.trusts("alt", gcPressed: true))
        guardState.uikit("alt", down: false)
        XCTAssertFalse(guardState.trusts("alt", gcPressed: true), "GCKeyboard lagging behind UIKit's key-up")
        XCTAssertFalse(guardState.trusts("alt", gcPressed: false))
        XCTAssertTrue(guardState.trusts("alt", gcPressed: true), "GCKeyboard caught up; a new ⌥ counts again")
        guardState.uikit("ralt", down: false)
        XCTAssertTrue(guardState.trusts("alt", gcPressed: true), "left and right ⌥ are tracked apart")
        XCTAssertFalse(guardState.trusts("ralt", gcPressed: true))
        guardState.uikit("ralt", down: true)
        XCTAssertTrue(guardState.trusts("ralt", gcPressed: true))
    }

    // MARK: t-N3 / t-N4

    /// R24e t-P1-1: in this 788pt area four cascaded 535pt windows leave no slot clear of every titlebar, so each TUI
    /// takes the spot hiding the least titlebar area: never squarely on another window, never worse than slot 0.
    func testTUICascadeFindsFreeBandPastFourWindows() throws {
        var placed: [CGRect] = (0..<4).map { FloatingLayout.openFrame(in: area, cascadeIndex: $0) }
        let hidden = { (f: CGRect, among: [CGRect]) in among.reduce(CGFloat(0)) { $0 + FloatingLayout.hiddenBar(of: $1, by: f) } }
        var launched: [CGRect] = []
        for app in ["org.omarchy.btop", "org.omarchy.htop", "org.omarchy.fastfetch"] {
            let frame = try XCTUnwrap(TUIFloatRule.frame(for: app, fontSize: 13, in: area, avoiding: placed))
            let slot0 = try XCTUnwrap(TUIFloatRule.frame(for: app, fontSize: 13, in: area))
            XCTAssertTrue(area.contains(frame))
            XCTAssertFalse(placed.contains(frame), "\(app) stacked on a window at \(frame)")
            XCTAssertLessThanOrEqual(hidden(frame, placed), hidden(slot0, placed), "\(app) at \(frame) among \(placed)")
            placed.append(frame); launched.append(frame)
        }
        XCTAssertEqual(Set(launched.map { [$0.minX, $0.minY] }).count, 3, "btop, htop and About never share a spot")
    }

    func testFreeSlotPicksLeastCoveredWhenEverythingIsTaken() {
        let base = CGRect(x: 100, y: 100, width: 400, height: 300)
        let small = CGRect(x: 0, y: 0, width: 520, height: 420)
        let everywhere: [CGRect] = FloatingLayout.cascadeOffsets.map { base.offsetBy(dx: CGFloat($0) * 36, dy: CGFloat($0) * 36) }
        let frame = FloatingLayout.freeSlot(for: base, avoiding: everywhere + [base], in: small, covers: TUIFloatRule.coversTitlebar)
        XCTAssertTrue(small.contains(frame))
        let hitsAtBase = (everywhere + [base]).filter { TUIFloatRule.coversTitlebar($0, of: base) }.count
        let hits = (everywhere + [base]).filter { TUIFloatRule.coversTitlebar($0, of: frame) }.count
        XCTAssertLessThanOrEqual(hits, hitsAtBase)
    }

    /// R24e t-P1-1: tall in-place pop-outs cannot all keep a clear bar in 788pt; each never lands on an earlier frame and
    /// never hides more titlebar than its in-place spot would.
    func testSuccessiveInPlacePopoutsNeverShareOneFrame() throws {
        for count in 2...4 {
            var space = Workspace()
            for _ in 0..<count { _ = space.add(Tile(kind: .terminal), in: area) }
            let ids = try XCTUnwrap(space.root).tiles.map(\.id)
            var frames: [CGRect] = []
            for id in ids.dropLast() {
                let spot = try XCTUnwrap(space.tiledFrames(in: area).first { $0.0.id == id }?.1)
                let inPlace = FloatingLayout.floatedFrame(from: spot, in: area, cascadeIndex: frames.count)
                // Pop the tile that now sits where the last one was popped from: the BSP refills that spot.
                XCTAssertTrue(space.popOut(id, in: area))
                let frame = try XCTUnwrap(space.popouts?.frames[id])
                XCTAssertFalse(frames.contains(frame), "pop-out \(frames.count + 1) of \(count) repeats a frame")
                let hidden = { (f: CGRect) in frames.reduce(CGFloat(0)) { $0 + FloatingLayout.hiddenBar(of: $1, by: f) } }
                XCTAssertLessThanOrEqual(hidden(frame), hidden(inPlace), "pop-out \(frames.count + 1) of \(count): \(frame) vs \(frames)")
                if frames.count == 1 { XCTAssertFalse(frames.contains { TUIFloatRule.coversTitlebar($0, of: frame) }, "room for the second") }
                frames.append(frame)
            }
        }
    }

    func testPrimaryCascadeSlotsComeFirst() {
        XCTAssertEqual(Array(FloatingLayout.cascadeOffsets.prefix(FloatingLayout.cascadeSlots)), Array(0..<FloatingLayout.cascadeSlots))
        XCTAssertEqual(Set(FloatingLayout.cascadeOffsets).count, FloatingLayout.cascadeOffsets.count)
    }
}
