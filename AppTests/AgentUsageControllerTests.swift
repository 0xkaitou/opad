import SwiftUI
import UIKit
import XCTest
@testable import OPad

private final class AgentsDrawnBox { var ids: [String] = [] }

/// The Agents bar pill and popover: fetching over the host exec channel, the empty state, the on/off switch and what
/// the popover draws.
@MainActor
final class AgentUsageControllerTests: XCTestCase {
    private var windows: [UIWindow] = []
    private var dirs: [URL] = []
    override func tearDown() {
        windows.forEach { $0.isHidden = true }; windows = []
        dirs.forEach { try? FileManager.default.removeItem(at: $0) }; dirs = []
        UserDefaults.standard.removeObject(forKey: AgentUsage.preference)
        super.tearDown()
    }

    private func makeWM() throws -> WindowManager {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        let wm = WindowManager(storage: dir)
        wm.agentUsage.stop()
        return wm
    }

    private static let output = "\n" + AgentUsage.marker + "\n" + #"""
    {"id":"claude","name":"Claude","email":"person@example.com","ready":true,"tierLabel":"Max",
     "limits":[{"label":"5h","percent":34,"resetsAt":"2099-01-01T00:00:00Z"}],"todayPrompts":4,"todayTotalTokens":1200000}
    """#

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private func drawn<V: View>(_ view: V) -> Set<String> {
        let box = AgentsDrawnBox()
        let h = UIHostingController(rootView: view.onPreferenceChange(PanelDrawnIDs.self) { box.ids = $0 })
        let size = h.sizeThatFits(in: CGSize(width: BarPanelLayout.width, height: 2000))
        let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: max(size.width, 1), height: max(size.height, 1))))
        window.rootViewController = h
        window.makeKeyAndVisible()
        windows.append(window)
        h.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        return Set(box.ids)
    }

    func testRefreshRunsTheUsageCommandAndParses() throws {
        let wm = try makeWM()
        var commands: [String] = []
        wm.agentUsage.testHostName = "devbox"
        wm.agentUsage.testExecutor = { command, maxBytes, _ in
            await MainActor.run { commands.append(command) }
            XCTAssertEqual(maxBytes, AgentUsage.maxOutputBytes)
            return Self.output
        }
        wm.agentUsage.refresh()
        waitUntil { !wm.agentUsage.agents.isEmpty }
        XCTAssertEqual(commands, [AgentUsage.fetchCommand])
        XCTAssertEqual(wm.agentUsage.agents.map(\.id), ["claude"])
        XCTAssertEqual(wm.agentUsage.hostName, "devbox")
        XCTAssertFalse(wm.agentUsage.loading)
        XCTAssertTrue(wm.agentUsage.showsPill)
        XCTAssertEqual(AgentUsage.pillText(wm.agentUsage.agents), "34%")
    }

    func testNoHostMeansAnEmptyStateAndNoPill() throws {
        let wm = try makeWM()
        wm.agentUsage.refresh()
        XCTAssertNil(wm.agentUsage.hostName)
        XCTAssertTrue(wm.agentUsage.agents.isEmpty)
        XCTAssertFalse(wm.agentUsage.showsPill)
        let ids = drawn(AgentsPanel(wm: wm, usage: wm.agentUsage))
        XCTAssertTrue(ids.contains("bar-agents-empty"), "\(ids.sorted())")
        XCTAssertFalse(ids.contains { $0.hasPrefix("bar-agents-summary") })
    }

    func testAFailedReadKeepsTheEmptyStateAndFlagsIt() throws {
        let wm = try makeWM()
        wm.agentUsage.testExecutor = { _, _, _ in throw RemoteFiles.Failure("timed out") }
        wm.agentUsage.refresh()
        waitUntil { wm.agentUsage.failed }
        XCTAssertTrue(wm.agentUsage.failed)
        XCTAssertTrue(wm.agentUsage.agents.isEmpty)
    }

    func testPopoverDrawsSummaryTierLimitsAndToday() throws {
        let wm = try makeWM()
        wm.agentUsage.testHostName = "devbox"
        wm.agentUsage.testExecutor = { _, _, _ in Self.output }
        wm.agentUsage.refresh()
        waitUntil { !wm.agentUsage.agents.isEmpty }
        let ids = drawn(AgentsPanel(wm: wm, usage: wm.agentUsage))
        XCTAssertTrue(ids.isSuperset(of: ["bar-agents-host", "bar-agents-summary-tokens", "bar-agents-summary-prompts",
                                          "bar-agents-summary-active", "bar-agents-tier-claude", "bar-agents-limit-claude-0",
                                          "bar-agents-today-claude"]), "\(ids.sorted())")
        XCTAssertFalse(ids.contains("bar-agents-empty"))
    }

    func testSwitchOffHidesThePillAndIsKept() throws {
        let wm = try makeWM()
        wm.agentUsage.testExecutor = { _, _, _ in Self.output }
        wm.agentUsage.refresh()
        waitUntil { !wm.agentUsage.agents.isEmpty }
        XCTAssertTrue(wm.agentUsage.showsPill)
        wm.agentUsage.setEnabled(false)
        XCTAssertFalse(wm.agentUsage.showsPill)
        XCTAssertEqual(UserDefaults.standard.object(forKey: AgentUsage.preference) as? Bool, false)
        XCTAssertFalse(AgentUsageController().enabled, "a new launch keeps it off")
        wm.agentUsage.setEnabled(true)
        XCTAssertTrue(wm.agentUsage.showsPill)
    }

    func testShellJSONPlacementShowsThePillBeforeAnyAgent() throws {
        let wm = try makeWM()
        XCTAssertFalse(wm.agentUsage.placed)
        var bar = wm.config.bar ?? BarPreferences()
        bar.layout = BarZoneLayout.parse(["right": ["omarchy.agents", "omarchy.audio"]])
        wm.config.bar = bar
        XCTAssertTrue(wm.agentUsage.placed)
        XCTAssertTrue(wm.agentUsage.showsPill, "placed by shell.json: shown with no data yet")
    }

    func testBarAgentsPanelOpensAndCloses() throws {
        let wm = try makeWM()
        wm.run(BarPanelKind.agents.rawValue)
        XCTAssertEqual(wm.panel, BarPanelKind.agents.rawValue)
        wm.run(BarPanelKind.agents.rawValue)
        XCTAssertNil(wm.panel)
    }

    func testFallbackHostPrefersThemeSyncHostElseFirstConfiguredHost() {
        let a = Host(name: "first", hostname: "100.64.0.1", username: "u", syncTheme: false)
        let b = Host(name: "primary", hostname: "100.64.0.2", username: "u", syncTheme: true)
        XCTAssertEqual(AgentUsageController.fallbackHost(from: [a, b])?.name, "primary")
        XCTAssertEqual(AgentUsageController.fallbackHost(from: [a])?.name, "first")
        XCTAssertNil(AgentUsageController.fallbackHost(from: []))
    }
}
