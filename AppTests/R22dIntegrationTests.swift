import XCTest
import UIKit
import WebKit
@testable import OPad

/// R22d: lock over the screensaver, workspace page clipping and the Cmd+R settle pass, through the real shell.
@MainActor final class R22dIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// p-R22d-1: ⌥⌃Q over the saver is the lock binding, passes the wake gate and locks; ⌥W, ⌥↵ and ⌥2 do not pass.
    func testLockChordOverScreensaverLocks() throws {
        let wm = WindowManager(storage: dir)
        _ = try XCTUnwrap(wm.open(.terminal))
        wm.run("start-screensaver")
        XCTAssertTrue(wm.screensaver.isActive)
        // R24g t-N1: a saver started on purpose has a 0.5 s start grace; the lock chord comes after it.
        XCTAssertTrue(wm.screensaver.recordKeyActivity(at: Date().addingTimeInterval(ScreensaverState.startGrace + 0.1)),
                      "⌥ going down wakes the saver")
        let lockKey = try XCTUnwrap(wm.match(.keyboardQ, flags: [.alternate, .control], rightOption: false))
        XCTAssertTrue(WakeKeyGate<UIKeyboardHIDUsage>.passesThrough(action: lockKey.action))
        var gate = WakeKeyGate<UIKeyboardHIDUsage>()
        gate.woke(by: [.keyboardLeftAlt], at: 0)
        XCTAssertTrue(gate.began(.keyboardLeftControl, at: 0.1))
        XCTAssertTrue(gate.began(.keyboardQ, at: 0.2))
        var lockGate = LockKeyGate<UIKeyboardHIDUsage>()
        for held in gate.handOff() { _ = lockGate.began(held, locked: true, at: 0.2) }
        wm.run(lockKey.action, hardware: true)
        XCTAssertTrue(wm.lock.isLocked, "the desktop is locked, not left open behind the woken saver")
        XCTAssertTrue(lockGate.ended(.keyboardQ, locked: true))
    }

    func testDestructiveChordsOverScreensaverStaySwallowed() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        let id = try XCTUnwrap(wm.open(.terminal))
        for (code, flags) in [(UIKeyboardHIDUsage.keyboardW, UIKeyModifierFlags.alternate), (.keyboardReturnOrEnter, .alternate), (.keyboard2, .alternate)] {
            let action = wm.match(code, flags: flags, rightOption: false)?.action
            XCTAssertNotNil(action)
            XCTAssertFalse(WakeKeyGate<UIKeyboardHIDUsage>.passesThrough(action: action), action ?? "")
        }
        XCTAssertEqual(wm.desk.current.root?.tiles.map(\.id), [id])
        XCTAssertFalse(wm.lock.isLocked)
    }

    /// w-NEW-D1: a Scrolling column past the right edge is clipped to its page, so sliding to ws2 shows none of it.
    func testScrollingColumnPastEdgeNeverReachesNextPage() throws {
        let wm = WindowManager(storage: dir)
        wm.desk.current = Workspace()
        for _ in 0..<3 { _ = try XCTUnwrap(wm.open(.terminal)) }
        wm.desk.current.setMode(.scrolling, in: wm.area)
        let page = CGRect(origin: .zero, size: wm.area.size)
        let frames = wm.desk.current.scrollingFrames(in: wm.area).map(\.1)
        XCTAssertFalse(frames.isEmpty)
        // Force the case from the verdict: one column 4 pt over the right edge.
        let sticking = CGRect(x: page.maxX - 300, y: page.minY, width: 304, height: page.height)
        for frame in frames + [sticking] {
            let shown = WorkspaceSlide.shownPart(frame: frame, page: page)
            guard !shown.isNull else { continue }
            XCTAssertLessThanOrEqual(shown.maxX, page.maxX)
            let onWs2 = shown.offsetBy(dx: WorkspaceSlide.offset(space: 0, active: 1, width: page.width), dy: 0)
            XCTAssertFalse(onWs2.intersects(page))
            let clip = WorkspaceSlide.pageClip(frame: frame, page: page)
            XCTAssertEqual(frame.minX + clip.minX, page.minX)
            XCTAssertEqual(frame.minX + clip.maxX, page.maxX)
        }
    }

    /// n-R2: the 0.15 s settle pass leaves a scroll the user began after didFinish alone, and still re-applies the
    /// restore when nothing moved the page.
    func testSettlePassKeepsUserScrollAndRestoresUntouchedPage() throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        window.addSubview(web); window.isHidden = false
        defer { window.isHidden = true }
        let loaded = expectation(description: "loaded")
        let probe = SettleLoadProbe { loaded.fulfill() }
        web.navigationDelegate = probe
        web.loadHTMLString("<html><body style='margin:0'><div style='height:6000px'></div></body></html>", baseURL: nil)
        wait(for: [loaded], timeout: 10)

        func eval(_ js: String) -> Any? {
            let done = expectation(description: js)
            var out: Any?
            web.evaluateJavaScript(js) { value, _ in out = value; done.fulfill() }
            wait(for: [done], timeout: 5)
            return out
        }
        let landed = try XCTUnwrap(WebModeReload.scroll(from: eval(WebModeReload.restoreReportingScript(scrollX: 0, scrollY: 1500))))
        XCTAssertEqual(landed.y, 1500, accuracy: 2)
        // Nothing the user did moved the page (late layout, WebKit's stale restore): the settle pass puts it back.
        _ = eval("window.scrollTo(0, 900); 0")
        _ = eval(WebModeReload.settleScript(scrollX: 0, scrollY: 1500) + " 0")
        XCTAssertEqual((eval("window.scrollY") as? NSNumber)?.doubleValue ?? -1, 1500, accuracy: 2)
        // The user scrolls on right after didFinish (a wheel on the page).
        _ = eval("window.dispatchEvent(new WheelEvent('wheel', { deltaY: 700 })); window.scrollTo(0, 2200); 0")
        _ = eval(WebModeReload.settleScript(scrollX: 0, scrollY: 1500) + " 0")
        XCTAssertEqual((eval("window.scrollY") as? NSNumber)?.doubleValue ?? -1, 2200, accuracy: 2, "the user's scroll is not pulled back")
    }
}

private final class SettleLoadProbe: NSObject, WKNavigationDelegate {
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
}
