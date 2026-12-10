import XCTest

final class KeyWindowRestoreTests: XCTestCase {
    private func act(key: Bool = false, others: Int = 0, locked: Bool = false, saver: Bool = false,
                     panel: Bool = false) -> KeyWindowRestore.Action {
        KeyWindowRestore.shouldRestore(shellIsKey: key, otherVisibleWindows: others, locked: locked, saverActive: saver,
                                       panelOpen: panel)
    }

    func testAPlayerThatLeftTheShellUnkeyedHandsTheKeysBackToThePage() {
        XCTAssertEqual(act(), .rekeyAndRefocus, "fullscreen video closed, nothing else on screen: re-key and refocus")
    }

    func testAWindowStillOnScreenKeepsTheKeys() {
        XCTAssertEqual(act(others: 1), .leave, "a sheet, picker or player still up keeps the keys")
        XCTAssertEqual(act(key: true, others: 1), .leave)
        XCTAssertEqual(act(others: 2, locked: true), .leave)
    }

    func testTheLockSaverOrAPanelGetTheKeyWindowButNoTileClaims() {
        XCTAssertEqual(act(locked: true), .rekey, "the lock screen needs the key window for its password")
        XCTAssertEqual(act(saver: true), .rekey)
        XCTAssertEqual(act(panel: true), .rekey)
        XCTAssertEqual(act(key: true, locked: true), .leave)
        XCTAssertEqual(act(key: true, saver: true), .leave)
        XCTAssertEqual(act(key: true, panel: true), .leave)
    }

    func testAKeyShellOnlyRefocusesTheTile() {
        XCTAssertEqual(act(key: true), .refocus, "WebKit re-keyed the shell but the page lost first responder")
    }

    func testATapRekeysOnlyAnUnkeyedShellOnScreenWithNothingElseUp() {
        XCTAssertTrue(KeyWindowRestore.tapRekeys(shellVisible: true, shellIsKey: false, otherVisibleWindows: 0))
        XCTAssertFalse(KeyWindowRestore.tapRekeys(shellVisible: true, shellIsKey: true, otherVisibleWindows: 0))
        XCTAssertFalse(KeyWindowRestore.tapRekeys(shellVisible: false, shellIsKey: false, otherVisibleWindows: 0))
        XCTAssertFalse(KeyWindowRestore.tapRekeys(shellVisible: true, shellIsKey: false, otherVisibleWindows: 1))
    }

    func testTheRestoreRunsNowAndAfterTheDismissal() {
        XCTAssertEqual(KeyWindowRestore.delays.first, 0)
        XCTAssertEqual(KeyWindowRestore.delays, KeyWindowRestore.delays.sorted())
        XCTAssertGreaterThanOrEqual(KeyWindowRestore.delays.last ?? 0, 0.3)
    }
}
