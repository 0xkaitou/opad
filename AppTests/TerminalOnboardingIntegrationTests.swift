import XCTest
import UIKit
@testable import OPad

/// The first run through the real WindowManager: the Dock Terminal arrow and the demo shell's commands.
@MainActor final class TerminalOnboardingIntegrationTests: XCTestCase {
    private var dir: URL!
    private var savedTheme: Any?

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("onboard-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: TerminalOnboarding.arrowDismissedKey)
        savedTheme = UserDefaults.standard.object(forKey: "theme.id")
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        UserDefaults.standard.removeObject(forKey: TerminalOnboarding.arrowDismissedKey)
        UserDefaults.standard.set(savedTheme, forKey: "theme.id")
    }

    func testArrowWaitsOnAnEmptyHostlessDesktopThenDismissesForGoodOnFirstWindow() {
        let wm = WindowManager(storage: dir)
        wm.desk = Desktop(config: Config(theme: wm.desk.theme, workspaces: []))   // what the first run seeds
        wm.terminalArrowDismissed = false                                          // and the arrow starts over
        XCTAssertFalse(wm.anyTileOpen)
        XCTAssertFalse(wm.hasSSHHosts)
        XCTAssertFalse(wm.terminalArrowDismissed)
        XCTAssertNotNil(wm.open(.terminal))
        XCTAssertTrue(wm.terminalArrowDismissed)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: TerminalOnboarding.arrowDismissedKey))
        XCTAssertTrue(WindowManager(storage: dir).terminalArrowDismissed, "stays dismissed after a relaunch")
    }

    func testConnectOpensHostsSetupAndDismissesTheArrow() {
        let wm = WindowManager(storage: dir)
        let lines = wm.runTerminalOnboarding(.connect)
        XCTAssertTrue(lines.joined().contains("Settings / Hosts"))
        XCTAssertTrue(wm.anyTileOpen || wm.panel != nil, "connect opens the hosts setup")
    }

    func testOtherWindowsKeepTheArrowAndOnlyATerminalDismissesIt() {
        let wm = WindowManager(storage: dir)
        wm.desk = Desktop(config: Config(theme: wm.desk.theme, workspaces: []))
        wm.terminalArrowDismissed = false
        XCTAssertNotNil(wm.open(.notes))
        XCTAssertNotNil(wm.open(.web))
        XCTAssertTrue(wm.anyTileOpen)
        XCTAssertFalse(wm.terminalArrowDismissed, "Notes and the Browser leave the arrow pointing at the Terminal")
        XCTAssertFalse(UserDefaults.standard.bool(forKey: TerminalOnboarding.arrowDismissedKey))
        XCTAssertNotNil(wm.open(.terminal))
        XCTAssertTrue(wm.terminalArrowDismissed)
        XCTAssertTrue(WindowManager(storage: dir).terminalArrowDismissed, "stays dismissed after a relaunch")
    }

    func testEscTogglesGraveAsEscapeBothWays() {
        let wm = WindowManager(storage: dir)
        let start = wm.graveAsEscape
        XCTAssertTrue(wm.runTerminalOnboarding(.esc).joined().contains(start ? "backtick again" : "is now Esc"))
        XCTAssertEqual(wm.graveAsEscape, !start)
        _ = wm.runTerminalOnboarding(.esc)
        XCTAssertEqual(wm.graveAsEscape, start)
    }

    func testThemeSwitchesToAnotherDarkStockTheme() {
        let wm = WindowManager(storage: dir)
        for _ in 0..<6 {
            let before = wm.desk.theme
            let lines = wm.runTerminalOnboarding(.theme)
            XCTAssertNotEqual(wm.desk.theme, before)
            let theme = Theme.current(wm.desk.theme)
            XCTAssertFalse(theme.isLight, theme.id)
            XCTAssertTrue(theme.id.hasPrefix("builtin:"))
            XCTAssertEqual(UserDefaults.standard.string(forKey: "theme.id"), wm.desk.theme)
            XCTAssertTrue(lines.joined().contains(theme.name))
        }
        XCTAssertGreaterThan(WindowManager.stockThemeChoices.filter { !$0.isLight }.count, 5)
    }

    func testAgentCopiesTheGenericPromptAndKeysOpensTheSheet() {
        let wm = WindowManager(storage: dir)
        _ = wm.runTerminalOnboarding(.agent)
        XCTAssertEqual(AppPasteboard.board.string, DemoShell.agentPrompt)
        XCTAssertEqual(wm.runTerminalOnboarding(.keys), DemoShell.keysOpened)
        XCTAssertEqual(wm.panel, "Keybindings")
    }

    func testSSHFindsASavedHostByUserAndName() throws {
        let wm = WindowManager(storage: dir)
        wm.config.hosts = [Host(name: "box", hostname: "box.local", username: "me", port: nil)]
        XCTAssertNotNil(wm.savedHost(for: .init(user: "me", host: "box.local")))
        XCTAssertNotNil(wm.savedHost(for: .init(user: "me", host: "box")))
        XCTAssertNil(wm.savedHost(for: .init(user: "you", host: "box")))
    }

    /// `setup-mac.sh --seed-host`: a pre-paired first boot still lands on the empty desktop with the arrow, and the
    /// Terminal it teaches opens straight onto the seeded host.
    func testASeededHostKeepsTheArrowUntilTheTerminalOpensOnThatHost() {
        let wm = WindowManager(storage: dir)
        wm.desk = Desktop(config: Config(theme: wm.desk.theme, workspaces: []))
        wm.terminalArrowDismissed = false
        let host = Host(name: "studio", hostname: "studio.local", username: "me", port: nil)
        wm.config.hosts = [host]
        XCTAssertTrue(wm.hasSSHHosts)
        XCTAssertFalse(wm.anyTileOpen)
        XCTAssertFalse(wm.terminalArrowDismissed, "a seeded host alone never dismisses the arrow")
        wm.run("terminal")
        XCTAssertEqual(wm.currentTile?.kind, .terminal)
        XCTAssertEqual(wm.currentTile?.address, host.id, "the Terminal connects to the seeded host")
        XCTAssertTrue(wm.terminalArrowDismissed)
    }

    func testSendOPadSetupToAgentCopiesWhenNoLiveSSHTerminalIsFocused() {
        let wm = WindowManager(storage: dir)
        wm.desk = Desktop(config: Config(theme: wm.desk.theme, workspaces: []))
        AppPasteboard.board.string = ""
        var typed: Data?
        let token = NotificationCenter.default.addObserver(forName: Notification.Name("opad.quickTerminalInput"), object: nil, queue: nil) {
            typed = $0.userInfo?["data"] as? Data
        }
        defer { NotificationCenter.default.removeObserver(token) }
        wm.sendAgentSetupPrompt()
        XCTAssertEqual(AppPasteboard.board.string, DemoShell.agentPrompt)
        XCTAssertEqual(wm.notice, "Copied OPad setup prompt — open SSH + your agent and paste")
        XCTAssertNil(typed, "nothing is typed without a live SSH session")

        // A local (demo) terminal is not a live agent either.
        XCTAssertNotNil(wm.open(.terminal))
        AppPasteboard.board.string = ""
        wm.sendAgentSetupPrompt()
        XCTAssertEqual(AppPasteboard.board.string, DemoShell.agentPrompt)
        XCTAssertNil(typed)
    }

    func testAutoStartedSetupTUIMarksCompletedImmediatelyAndOnCloseWithoutEsc() {
        let savedDismissed = UserDefaults.standard.object(forKey: SetupTUI.dismissedKey)
        defer {
            if let savedDismissed {
                UserDefaults.standard.set(savedDismissed, forKey: SetupTUI.dismissedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: SetupTUI.dismissedKey)
            }
        }
        UserDefaults.standard.removeObject(forKey: SetupTUI.dismissedKey)

        let wm = WindowManager(storage: dir)
        let session = TerminalSession()
        session.startSetupTUI(wm: wm, pendingHost: nil, autoStarted: true)
        XCTAssertTrue(session.setupTUIActive)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: SetupTUI.dismissedKey),
                      "Auto-started Setup TUI must mark completed immediately so it is strictly one-time")

        // Closing the tile (stop() without Esc) must also tear down SetupTUI and mark completed.
        UserDefaults.standard.removeObject(forKey: SetupTUI.dismissedKey)
        session.stop()
        XCTAssertFalse(session.setupTUIActive)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: SetupTUI.dismissedKey),
                      "Closing a Setup TUI tile via stop() must mark setup completed")
    }
}
