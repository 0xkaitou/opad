import XCTest
import CoreGraphics

/// R22i: the app's own 'manual' scroll restoration is marked so a reload started mid-load never mistakes it for the
/// page's, only a real scroll (not a tap) leaves a restored reload alone, a #fragment reload's jump before load is
/// answered, a fresh viewport meta copying our zoomed write is merged instead of adopted, Esc in fullscreen goes to an
/// open address bar first, move-scratchpad keeps the guest, and a direction into a window covered by another
/// workspace's pinned pop-out focuses that pop-out.
final class R22iFixTests: XCTestCase {
    private let area = CGRect(x: 10, y: 38, width: 1174, height: 788)

    // MARK: s-N1 / s-N2 / s-N3: the document-start script

    func testManualSettingIsMarkedAndHandedBackEverywhere() {
        let script = WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400)
        XCTAssertTrue(script.contains("const key = '\(WebModeReload.manualMarkerKey)' + location.pathname + location.search;"))
        XCTAssertTrue(script.contains("const ours = real === 'manual' && left !== null;"), "a leftover of ours is recognised")
        XCTAssertTrue(script.contains("if (real === 'manual' && !ours) window.__opadPageManualScroll = true;"), "only the page's own counts")
        XCTAssertTrue(script.contains("const before = ours ? (left || 'auto') : real;"), "the value it replaced goes back")
        XCTAssertTrue(script.contains("sessionStorage.setItem(key, before)"))
        XCTAssertTrue(script.contains("sessionStorage.removeItem(key)"))
        XCTAssertTrue(script.contains("addEventListener('beforeunload', back, { once: true });"))
        XCTAssertTrue(script.contains("addEventListener('pagehide', back, { once: true });"))
        XCTAssertEqual(WebModeReload.handBackScript, "if (window.__opadManualRestoreBack) window.__opadManualRestoreBack();")
    }

    func testOnlyARealScrollMarksTheReloadTouched() {
        let script = WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400)
        XCTAssertFalse(script.contains("'mousedown'"), "a click is not a scroll")
        XCTAssertFalse(script.contains("'pointerdown'"))
        XCTAssertFalse(script.contains("addEventListener('touchstart', mark"), "a tap is not a scroll")
        XCTAssertTrue(script.contains("addEventListener('wheel', mark, { capture: true, passive: true });"))
        XCTAssertTrue(script.contains("if (\(WebModeReload.scrollKeys).includes(e.key)) mark();"))
        XCTAssertTrue(script.contains("> \(WebModeReload.touchSlop)) mark();"), "a finger that moves past the slop")
        for key in ["' '", "'ArrowDown'", "'PageDown'", "'Home'", "'End'"] { XCTAssertTrue(WebModeReload.scrollKeys.contains(key), key) }
        XCTAssertFalse(WebModeReload.scrollKeys.contains("'Shift'"))
    }

    func testFragmentReloadAnswersOneScrollBeforeLoad() {
        let script = WebModeReload.manualRestoreScript(scrollX: 0, scrollY: 2400)
        XCTAssertTrue(script.contains("if (!location.hash) return;"), "only a #fragment reload")
        // R22j s-N3: answers every off-spot scroll until load (no longer one-shot).
        XCTAssertTrue(script.contains("const answer = () => { if (!off()) return;"))
        XCTAssertTrue(script.contains("if (!loaded && !(\(WebModeReload.leftAlone))) scrollTo(0, 2400); else removeEventListener('scroll', answer);"))
        XCTAssertTrue(script.contains("addEventListener('load', () => removeEventListener('scroll', answer), { once: true });"))
    }

    // MARK: z NEW-1: a fresh meta is merged against our last write

    func testZoomScriptMergesAFreshMetaAgainstTheLastWrite() {
        let source = ZoomScript.source(zoom: 2, tile: 834, bare: 834)
        XCTAssertTrue(source.contains("window.__opadViewportMerge = (content, wroteContent, original) =>"))
        XCTAssertTrue(source.contains("if (meta && meta.dataset.opadOriginal === undefined && window.__opadZoomLastWrote !== undefined)"))
        XCTAssertTrue(source.contains("window.__opadZoomLastWrote = content; window.__opadZoomLastOriginal = meta.dataset.opadOriginal;"))
    }

    // MARK: z NEW-3: Esc order in fullscreen

    func testFullscreenEscapeWaitsForAnOpenWebBar() {
        XCTAssertTrue(FullscreenEscape.takes(fullscreen: true, terminal: false, chromeWantsEscape: false))
        XCTAssertFalse(FullscreenEscape.takes(fullscreen: true, terminal: false, chromeWantsEscape: true), "the bar takes the first Esc")
        XCTAssertFalse(FullscreenEscape.takes(fullscreen: true, terminal: true, chromeWantsEscape: false), "a terminal keeps Esc")
        XCTAssertFalse(FullscreenEscape.takes(fullscreen: false, terminal: false, chromeWantsEscape: false))
    }

    // MARK: w-I1: move-scratchpad keeps the guest

    func testMoveScratchpadDoesNotEndTheGuest() {
        XCTAssertFalse(GuestFocus.ends("move-scratchpad"))
        for action in ["move-left", "move-right", "move1", "move9", "send3", "swap-left", "focus-left", "left"] {
            XCTAssertTrue(GuestFocus.ends(action), action)
        }
    }

    // MARK: w-I2: a direction into a covered window

    /// ws1: two tiles side by side, focus on the left one. ws2: a pinned pop-out with `cover` as its frame.
    private func desk(cover: (CGRect) -> CGRect) -> (Desktop, pop: UUID, left: UUID, right: UUID) {
        var desk = Desktop(config: Config())
        var ws1 = Workspace()
        for _ in 0..<2 { _ = ws1.add(Tile(kind: .terminal), in: area) }
        let frames = ws1.tiledFrames(in: area)
        let left = frames.min { $0.1.minX < $1.1.minX }!, right = frames.max { $0.1.minX < $1.1.minX }!
        ws1.focus = left.0.id
        var ws2 = Workspace()
        for _ in 0..<2 { _ = ws2.add(Tile(kind: .terminal), in: area) }
        let pop = ws2.root!.tiles[1].id
        XCTAssertTrue(ws2.togglePinnedPopout(pop, in: area))
        ws2.setPopoutFrame(pop, cover(right.1), in: area)
        desk.spaces[0] = ws1
        desk.spaces[1] = ws2
        desk.active = 0
        return (desk, pop, left.0.id, right.0.id)
    }

    func testDirectionIntoACoveredWindowFocusesTheCoveringPopout() {
        // The pop-out's body starts as high as a pop-out may (its titlebar fills the band above it), so only body plus
        // titlebar cover the right window.
        let top = area.minY + FloatingLayout.titlebarHeight
        var (desk, pop, left, right) = desk { CGRect(x: $0.minX - 4, y: top, width: $0.width + 8, height: $0.maxY - top) }
        let body = desk.spaces[1].popoutFrames(in: area).first { $0.0.id == pop }!.1
        let tiled = desk.current.tiledFrames(in: area).first { $0.0.id == right }!.1
        XCTAssertFalse(body.contains(tiled), "the body alone does not cover it")
        XCTAssertEqual(desk.coveringPopout(of: right, in: area), pop)
        XCTAssertNil(desk.coveringPopout(of: left, in: area))
        desk.moveFocus(.right, in: area)
        XCTAssertEqual(desk.current.focus, left, "R22j w-J1: the workspace's own focus stays on the window you can see")
        XCTAssertEqual(desk.guest?.tile, pop, "the window you see there takes the keys")
        XCTAssertEqual(desk.focusedTile?.id, pop)
    }

    func testDirectionIntoAPartlyCoveredWindowStaysOnTheWindow() {
        var (desk, pop, _, right) = desk { CGRect(x: $0.minX + 40, y: $0.minY + 40, width: $0.width / 2, height: $0.height / 2) }
        XCTAssertNil(desk.coveringPopout(of: right, in: area))
        desk.moveFocus(.right, in: area)
        XCTAssertEqual(desk.current.focus, right)
        XCTAssertNil(desk.guest)
        XCTAssertNotEqual(desk.focusedTile?.id, pop)
    }

    func testNoMoveNoGuest() {
        var (desk, _, left, _) = desk { $0 }
        desk.moveFocus(.left, in: area)
        XCTAssertEqual(desk.current.focus, left, "already at the edge")
        XCTAssertNil(desk.guest)
    }
}
