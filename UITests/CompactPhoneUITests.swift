import XCTest

final class CompactPhoneUITests: XCTestCase {
    private let app = XCUIApplication()

    func testCompactPhoneModeRendersWaybarBelowDynamicIslandAndQuickKeys() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Compact iPhone layout UI test runs on iPhone")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-onboarding.completed", "YES"]
        app.launchEnvironment["OPAD_TEST_WORKSPACE"] = UUID().uuidString
        app.launch()

        let commands = app.buttons["Open commands"]
        XCTAssertTrue(commands.waitForExistence(timeout: 10))
        // Bar must sit cleanly below the iPhone Dynamic Island / notch safe area.
        XCTAssertGreaterThanOrEqual(commands.frame.minY, 40)

        for ws in 1...5 {
            XCTAssertTrue(app.buttons["Workspace \(ws)"].exists)
        }
        XCTAssertTrue(app.otherElements["compact-quick-keys"].waitForExistence(timeout: 5))

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "s10-iphone"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
