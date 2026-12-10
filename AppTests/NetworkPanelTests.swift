import SwiftUI
import XCTest
@testable import OPad

/// The Network bar panel: Open iPad Settings in every build, the Saved Networks switcher in managed Wi-Fi builds.
private final class DrawnBox { var ids: [String] = [] }

@MainActor
final class NetworkPanelTests: XCTestCase {
    private var windows: [UIWindow] = []
    override func tearDown() { windows.forEach { $0.isHidden = true }; windows = []; super.tearDown() }

    /// Hosts `view` in a window and returns the identifiers of the panel pieces it drew.
    private func drawn<V: View>(_ view: V) -> Set<String> {
        let box = DrawnBox()
        let h = UIHostingController(rootView: view.frame(width: BarPanelLayout.width).onPreferenceChange(PanelDrawnIDs.self) { box.ids = $0 })
        let size = h.sizeThatFits(in: CGSize(width: BarPanelLayout.width, height: 2000))
        let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: max(size.width, 1), height: max(size.height, 1))))
        window.rootViewController = h
        window.makeKeyAndVisible()
        windows.append(window)
        h.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertGreaterThan(size.height, 20)
        return Set(box.ids)
    }

    func testFooterHasOpenSettingsAndTheControlCenterHint() {
        let ids = drawn(NetworkSettingsFooter(theme: Theme.current("builtin:tokyo-night")) {})
        XCTAssertTrue(ids.isSuperset(of: ["bar-network-open-settings", "bar-row-settings", "bar-network-settings-hint"]), "\(ids.sorted())")
    }

    func testSavedNetworksMarkTheActiveOneAndOfferForget() {
        let theme = Theme.current("builtin:tokyo-night")
        let saved = [SavedWiFiNetwork(ssid: "Home", hasPassphrase: true), SavedWiFiNetwork(ssid: "Cafe", hasPassphrase: false)]
        let ids = drawn(SavedNetworksSection(saved: saved, current: "Cafe", highlightedID: nil, theme: theme, onSwitch: { _ in }, onForget: { _ in }))
        XCTAssertTrue(ids.isSuperset(of: ["bar-network-saved", "bar-row-saved-Home", "bar-row-saved-Cafe",
                                          "bar-network-forget-Home", "bar-network-forget-Cafe", "bar-network-active-Cafe"]), "\(ids.sorted())")
        XCTAssertFalse(ids.contains("bar-network-active-Home"), "only the live network is marked")
        XCTAssertFalse(ids.contains("bar-network-saved-empty"))
        let empty = drawn(SavedNetworksSection(saved: [], current: nil, highlightedID: nil, theme: theme, onSwitch: { _ in }, onForget: { _ in }))
        XCTAssertTrue(empty.contains("bar-network-saved-empty"))
    }

    /// The whole Network panel as this build compiles it: Open iPad Settings always; Saved Networks only when managed.
    func testNetworkPanelInThisBuild() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("network-panel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wm = WindowManager(storage: dir)
        let ids = drawn(BarDropdown(wm: wm, wifi: wm.wifi, kind: .network))
        XCTAssertTrue(ids.contains("bar-network-open-settings"), "\(ids.sorted())")
        XCTAssertTrue(ids.contains("bar-network-settings-hint"), "\(ids.sorted())")
        XCTAssertEqual(ids.contains { $0.hasPrefix("bar-network-saved") }, Wireless.managed, "Saved Networks only in managed Wi-Fi builds")
    }
}
