import XCTest
import UIKit
import SwiftUI
@testable import OPad

/// R24b P2 polish, through the app's real views and lifecycle hooks.
@MainActor final class R24bPolishIntegrationTests: XCTestCase {
    /// n-N4: Notes saves the moment the app resigns or backgrounds, not only after the 2 s debounce.
    func testNotesFlushesWhenTheAppLeaves() {
        XCTAssertTrue(NotesTile.flushTriggers.contains(UIApplication.willResignActiveNotification))
        XCTAssertTrue(NotesTile.flushTriggers.contains(UIApplication.didEnterBackgroundNotification))
    }

    private func height<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        let host = UIHostingController(rootView: view)
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    /// n-N8: at a 290 pt Settings width the action drops below its status instead of truncating.
    func testSettingsActionRowStacksWhenNarrow() {
        let row = SettingsActionRow { Text("No sites remembered for mic or camera") } action: {
            Button {} label: { Text("Reset site mic/camera permissions") }
        }
        let wide = height(row, width: 1000)
        let narrow = height(row, width: 260)
        XCTAssertGreaterThan(narrow, wide * 1.5, "the button gets its own line")
    }

    /// t-N4: the no-host line names the app and says where to fix it.
    func testMissingHostLineIsFriendly() {
        let line = TerminalSession.missingHostLine(name: "About")
        XCTAssertTrue(line.contains("About"))
        XCTAssertTrue(line.contains("Settings"))
        XCTAssertFalse(line.contains("$("))
        XCTAssertTrue(line.contains("⌥ ,"))
        XCTAssertTrue(TerminalSession.missingHostLine(name: "About", leader: .cmdOption).contains("⌘⌥ ,"), "the hint names the leader in use")
    }
}
