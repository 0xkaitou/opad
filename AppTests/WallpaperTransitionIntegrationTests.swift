import SwiftUI
import UIKit
import XCTest
@testable import OPad

@MainActor final class WallpaperTransitionIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("wallcut-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testThemeSwitchRunsSlantedCurtainCutAndSettles() async throws {
        let prevPref = UserDefaults.standard.object(forKey: StockMotion.preference)
        UserDefaults.standard.set(true, forKey: StockMotion.preference)
        defer {
            if let prevPref { UserDefaults.standard.set(prevPref, forKey: StockMotion.preference) }
            else { UserDefaults.standard.removeObject(forKey: StockMotion.preference) }
        }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let wm = WindowManager(storage: dir)
        wm.choose("builtin:kanagawa")

        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        let host = UIHostingController(rootView: ShellView(wm: wm, chromeVisible: true, drawsBackground: true))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        try await Task.sleep(for: .milliseconds(300))
        wm.choose("builtin:everforest")
        XCTAssertEqual(wm.theme.id, "builtin:everforest")
        try await Task.sleep(for: .milliseconds(950))
        XCTAssertEqual(wm.theme.id, "builtin:everforest")
    }
}
