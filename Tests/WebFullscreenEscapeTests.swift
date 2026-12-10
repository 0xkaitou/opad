import XCTest

final class WebFullscreenEscapeTests: XCTestCase {
    typealias P = WebFullscreenEscape
    func testEscapeExitsOnlyWhileFullscreen() {
        XCTAssertTrue(P.shouldExit(key: .escape, modifiers: .init(), graveAsEscape: false, inFullscreen: true))
        XCTAssertFalse(P.shouldExit(key: .escape, modifiers: .init(), graveAsEscape: false, inFullscreen: false), "passes through to the page")
    }
    func testGraveExitsOnlyWhenGraveAsEscapeAndUnmodified() {
        XCTAssertTrue(P.shouldExit(key: .grave, modifiers: .init(), graveAsEscape: true, inFullscreen: true))
        XCTAssertFalse(P.shouldExit(key: .grave, modifiers: .init(), graveAsEscape: false, inFullscreen: true))
        XCTAssertFalse(P.shouldExit(key: .grave, modifiers: .init(shift: true), graveAsEscape: true, inFullscreen: true))
        XCTAssertFalse(P.shouldExit(key: .grave, modifiers: .init(command: true), graveAsEscape: true, inFullscreen: true))
        XCTAssertFalse(P.shouldExit(key: .grave, modifiers: .init(option: true), graveAsEscape: true, inFullscreen: true))
        XCTAssertFalse(P.shouldExit(key: .grave, modifiers: .init(), graveAsEscape: true, inFullscreen: false))
        XCTAssertFalse(P.shouldExit(key: .escape, modifiers: .init(control: true), graveAsEscape: true, inFullscreen: true))
        XCTAssertFalse(P.shouldExit(key: .other, modifiers: .init(), graveAsEscape: true, inFullscreen: true))
    }
}
