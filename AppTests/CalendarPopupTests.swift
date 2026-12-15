import SwiftUI
import XCTest
@testable import OPad

@MainActor
final class CalendarPopupTests: XCTestCase {
    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso + "T12:00:00Z")! }
    private func host(_ now: Date) -> UIHostingController<AnyView> {
        let theme = Theme.current("builtin:tokyo-night")
        let h = UIHostingController(rootView: AnyView(CalendarPopup(theme: theme, now: now).fixedSize()))
        h.view.backgroundColor = UIColor(white: 0.1, alpha: 1)
        let size = h.sizeThatFits(in: CGSize(width: 800, height: 1200))
        h.view.frame = CGRect(origin: .zero, size: size)
        h.view.layoutIfNeeded()
        return h
    }

    /// Six rows always: February (4 real weeks) and December must give the popup the identical size, so it never jumps between months.
    func testPopupHeightIsIdenticalInEveryMonth() {
        let sizes = ["2026-02-10", "2026-12-01", "2027-05-20", "2024-02-29"].map { host(date($0)).view.bounds.size }
        XCTAssertTrue(sizes.allSatisfy { $0 == sizes[0] }, "\(sizes)")
        XCTAssertEqual(sizes[0].width, 426 + 28, accuracy: 0.5)   // upstream grid width + 14 pt panel padding either side
    }

    func testRendersProofImage() throws {
        let h = host(date("2026-12-01"))
        let window = UIWindow(frame: h.view.bounds); window.rootViewController = h; window.makeKeyAndVisible()
        h.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: h.view.bounds.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 2; return f }()).image { _ in
            h.view.drawHierarchy(in: h.view.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        try png.write(to: URL(fileURLWithPath: "/tmp/calendar-sim.png"))
        XCTAssertGreaterThan(png.count, 5_000)
    }

    private final class MockPointerEvent: UIEvent {
        private let mask: UIEvent.ButtonMask
        init(buttonMask: UIEvent.ButtonMask) {
            self.mask = buttonMask
            super.init()
        }
        override var buttonMask: UIEvent.ButtonMask { mask }
    }

    private func allCatcherViews(in root: UIView) -> [SecondaryClickCatcher.CatcherView] {
        var found: [SecondaryClickCatcher.CatcherView] = []
        if let catcher = root as? SecondaryClickCatcher.CatcherView { found.append(catcher) }
        for sub in root.subviews { found.append(contentsOf: allCatcherViews(in: sub)) }
        return found
    }

    func testBarSecondaryClickCatcherClaimsOnlySecondaryButtonEvents() throws {
        var primaryCount = 0
        var secondaryCount = 0
        let root = Button { primaryCount += 1 } label: {
            Text("12:00").frame(width: 120, height: 28)
        }
        .buttonStyle(BarPressStyle())
        .barSecondaryClick { secondaryCount += 1 }

        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 60))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let catchers = allCatcherViews(in: window)
        let catcher = try XCTUnwrap(catchers.first, "barSecondaryClick must install SecondaryClickCatcher")
        let center = CGPoint(x: catcher.bounds.midX, y: catcher.bounds.midY)

        // Secondary click must be claimed exclusively by CatcherView so the primary button underneath never fires.
        let secondaryHit = catcher.hitTest(center, with: MockPointerEvent(buttonMask: .secondary))
        XCTAssertTrue(secondaryHit === catcher, "secondary-button click must hit CatcherView exclusively")

        // Primary click, touch tap (empty mask), and nil event must pass straight through to the button underneath.
        XCTAssertNil(catcher.hitTest(center, with: MockPointerEvent(buttonMask: .primary)))
        XCTAssertNil(catcher.hitTest(center, with: MockPointerEvent(buttonMask: [])))
        XCTAssertNil(catcher.hitTest(center, with: nil))

        // Verify the attached gesture recognizer requires .secondary and invokes only the secondary action.
        let tap = try XCTUnwrap(catcher.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
        XCTAssertEqual(tap.buttonMaskRequired, .secondary)
        let target = try XCTUnwrap(tap.value(forKey: "_targets") as? [NSObject]).first
        let coordinator = try XCTUnwrap(target?.value(forKey: "target") as? SecondaryClickCatcher.Coordinator)
        coordinator.clicked(tap)

        XCTAssertEqual(secondaryCount, 1)
        XCTAssertEqual(primaryCount, 0, "secondary click must never trigger the primary action")
    }

    func testWaybarClockRightClickCyclesFormatWithoutOpeningCalendar() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-clock-rc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let previousFormat = UserDefaults.standard.object(forKey: "bar.clockFormat")
        defer {
            if let previousFormat { UserDefaults.standard.set(previousFormat, forKey: "bar.clockFormat") }
            else { UserDefaults.standard.removeObject(forKey: "bar.clockFormat") }
            try? FileManager.default.removeItem(at: dir)
        }
        UserDefaults.standard.set(ClockFormat.standard, forKey: "bar.clockFormat")

        let wm = WindowManager(storage: dir)
        wm.agentUsage.stop()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = ShellWindow(windowScene: scene)
        window.manager = wm
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.frame = CGRect(x: 0, y: 0, width: 1210, height: 834)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        let clockFrame = try XCTUnwrap(wm.barIconFrames[BarPanelKind.calendar.rawValue], "Waybar clock frame must be registered")
        XCTAssertFalse(clockFrame.isEmpty)

        // Locate the SecondaryClickCatcher overlay aligned with the Waybar clock slot.
        let clockCatcher = try XCTUnwrap(allCatcherViews(in: window).first { catcher in
            let frameInWindow = catcher.convert(catcher.bounds, to: window)
            return !frameInWindow.isEmpty && frameInWindow.intersects(clockFrame)
        }, "Waybar clock must have a SecondaryClickCatcher overlay")

        // Secondary click hits the catcher exclusively; primary click passes through to the Calendar button.
        let center = CGPoint(x: clockCatcher.bounds.midX, y: clockCatcher.bounds.midY)
        XCTAssertTrue(clockCatcher.hitTest(center, with: MockPointerEvent(buttonMask: .secondary)) === clockCatcher)
        XCTAssertNil(clockCatcher.hitTest(center, with: MockPointerEvent(buttonMask: .primary)))

        let tap = try XCTUnwrap(clockCatcher.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
        XCTAssertEqual(tap.buttonMaskRequired, .secondary)
        let target = try XCTUnwrap(tap.value(forKey: "_targets") as? [NSObject]).first
        let coordinator = try XCTUnwrap(target?.value(forKey: "target") as? SecondaryClickCatcher.Coordinator)

        // Right-click 1: cycles clock format, Calendar stays closed.
        let expected1 = ClockFormat.next(after: ClockFormat.standard)
        coordinator.clicked(tap)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(UserDefaults.standard.string(forKey: "bar.clockFormat"), expected1)
        XCTAssertNil(wm.panel, "right-clicking the clock must never open the Calendar")

        // Right-click 2: cycles again, Calendar still closed.
        let expected2 = ClockFormat.next(after: expected1)
        coordinator.clicked(tap)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(UserDefaults.standard.string(forKey: "bar.clockFormat"), expected2)
        XCTAssertNil(wm.panel, "repeated right-clicks on the clock must keep the Calendar closed")

        // Primary action: opens/toggles the Calendar and leaves clock format untouched.
        wm.run(BarPanelKind.calendar.rawValue)
        XCTAssertEqual(wm.panel, BarPanelKind.calendar.rawValue)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "bar.clockFormat"), expected2)
    }
}
