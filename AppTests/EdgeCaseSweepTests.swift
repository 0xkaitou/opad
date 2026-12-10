import SwiftUI
import UIKit
import XCTest
@testable import OPad

/// The audit's stress cases on the real shell: every stock theme in quick succession with the Bar at the bottom, the
/// Dock off and notifications on screen, without a crash, a stuck preview or a lost setting.
@MainActor
final class EdgeCaseSweepTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testRapidThemeSwitchingWithBottomBarNoDockAndNotifications() throws {
        let wm = WindowManager(storage: dir)
        wm.config.bar = BarSettings.setting(position: .bottom, in: wm.config.bar)
        wm.config.dock = DockModel.setting(visibility: .off, in: wm.config.dock)
        _ = wm.open(.terminal)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        window.rootViewController = DesktopHostingController(rootView: ShellView(wm: wm))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for n in 1...3 { wm.notifications.post(title: "Sweep \(n)", body: "edge case", kind: .info) }

        let stock = Theme.all.filter { $0.id.hasPrefix("builtin:") }
        XCTAssertGreaterThanOrEqual(stock.count, 24, "every stock Omarchy theme ships")
        for _ in 0..<2 {
            for theme in stock {
                wm.choose(theme.id)
                window.rootViewController?.view.setNeedsLayout()
                window.rootViewController?.view.layoutIfNeeded()
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let last = try XCTUnwrap(stock.last)
        XCTAssertEqual(wm.desk.theme, last.id)
        XCTAssertEqual(wm.theme.id, last.id, "no preview left over")
        XCTAssertEqual(BarSettings.position(wm.config.bar), .bottom)
        XCTAssertEqual(DockModel.visibility(wm.config.dock), .off)
        XCTAssertNil(wm.panel)
    }
}
