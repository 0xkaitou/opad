import XCTest

final class OnboardingUITests: XCTestCase {
    private let app = XCUIApplication()

    /// First run (C14): no wizard. The live desktop with a local terminal and Omarchy's two welcome toasts.
    func testFreshInstallLandsOnDesktopWithWelcomeToasts() throws {
        app.terminate()
        app.launchArguments = ["-OPadResetOnboarding", "YES"]
        app.launchEnvironment["OPAD_TEST_WORKSPACE"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["Omarchy Menu"].waitForExistence(timeout: 8))
        let theme = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Try a different theme'")).firstMatch
        XCTAssertTrue(theme.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Learn Keybindings'")).firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["setup-step"].firstMatch.exists)
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["-OPadResetOnboarding", "YES", "-OPadForceSetupWizard", "YES"]
        app.launchEnvironment["OPAD_TEST_WORKSPACE"] = UUID().uuidString
        app.launch()
        app.launchArguments = []
    }

    private func checkStep(_ number: Int) {
        let heading = app.descendants(matching: .any)["setup-step"].firstMatch
        let reached = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == 1 AND value == %@", String(number)),
            object: heading
        )
        XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 6), .completed)
        XCTAssertFalse(app.buttons["Omarchy Menu"].exists)
        XCTAssertFalse(app.buttons["Workspace 1"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }

    // A connected keyboard and a usable network can take the user straight
    // from theme selection to the optional host. Skip only outstanding checks.
    private func passHardwareChecks(withKeyboard: Bool) throws {
        let heading = app.descendants(matching: .any)["setup-step"].firstMatch
        let leftWelcome = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value IN %@", ["2", "3", "4"]), object: heading
        )
        XCTAssertEqual(XCTWaiter.wait(for: [leftWelcome], timeout: 5), .completed)
        for _ in 0..<3 {
            let step = heading.value as? String
            if step == "4" { break }
            guard step == "2" || step == "3" else { continue }
            if withKeyboard { try key(22, []) }
            else { app.buttons["setup-skip"].tap() }
        }
        checkStep(4)
    }

    private func capture(_ name: String) throws {
        let frame = XCTAttachment(screenshot: app.screenshot())
        frame.name = name
        frame.lifetime = .keepAlways
        add(frame)
        if ProcessInfo.processInfo.environment["OPAD_HID_SESSION"] != nil {
            try host(["frame": name])
        }
    }

    func testTouchSetupResumesAndRevealsTerminal() throws {
        checkStep(1)
        try capture("welcome")
        app.buttons["setup-next"].tap()
        try passHardwareChecks(withKeyboard: false)
        app.terminate()
        app.launch()
        checkStep(4)
        try capture("first-host")
        app.buttons["Add with password"].tap()
        XCTAssertTrue(app.secureTextFields["Password"].waitForExistence(timeout: 3))
        app.buttons["setup-host-back"].tap()
        app.buttons["Add with Ed25519 key"].tap()
        app.buttons["Generate a new key"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["setup-host-public-key"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["setup-copy-install-command"].waitForExistence(timeout: 3))
        app.buttons["setup-host-back"].tap()
        for _ in 0..<3 {
            if app.buttons["setup-finish"].exists { break }
            if (app.descendants(matching: .any)["setup-step"].firstMatch.value as? String) == "6" {
                let pointer = app.staticTexts["guided-power-pointer"]
                XCTAssertTrue(pointer.waitForExistence(timeout: 3))
                XCTAssertTrue(pointer.label.contains("TRIPLE-CLICK POWER BUTTON"))
                try capture("guided-access")
                XCUIDevice.shared.orientation = .portrait
                let movedToTop = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    self.app.frame.height > self.app.frame.width && pointer.frame.midY < self.app.frame.height * 0.15
                        && pointer.frame.midX > self.app.frame.midX
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [movedToTop], timeout: 5), .completed)
                XCUIDevice.shared.orientation = .landscapeLeft
            }
            app.buttons["setup-skip"].tap()
        }
        checkStep(7)
        try capture("ready")
        app.buttons["setup-finish"].tap()
        XCTAssertTrue(app.buttons["Omarchy Menu"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        try capture("first-workspace")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Omarchy Menu"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.descendants(matching: .any)["setup-step"].firstMatch.exists)
        app.buttons["Workspace 7"].tap()
        app.buttons["Omarchy Menu"].tap()
        let menuInput = app.textFields["omarchy-menu-input"]
        XCTAssertTrue(menuInput.waitForExistence(timeout: 4))
        menuInput.typeText("run setup again\n")
        checkStep(1)
        app.buttons["setup-back"].tap()
        XCTAssertTrue(app.buttons["Omarchy Menu"].waitForExistence(timeout: 6))
        app.buttons["Workspace 1"].tap()
        let closeButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "workspace-0-close-"))
        func toggleHeaders() {
            app.buttons["waybar-tile-actions"].tap()
            let headersButton = app.buttons["context-bar-minimal"]
            XCTAssertTrue(headersButton.waitForExistence(timeout: 3))
            headersButton.tap()
        }
        toggleHeaders()
        XCTAssertTrue(app.buttons["workspace-0-close-terminal"].waitForExistence(timeout: 4))
        XCTAssertEqual(closeButtons.count, 1)
        toggleHeaders()
    }

    func testKeyboardOnlySetupAndBack() throws {
        checkStep(1)
        try key(40, []) // Return
        try passHardwareChecks(withKeyboard: true)
        for _ in 0..<3 {
            if app.buttons["setup-finish"].exists { break }
            try key(22, [])
        }
        checkStep(7)
        try key(41, []) // Back returns to an earlier available step.
        XCTAssertFalse(app.buttons["setup-finish"].exists)
        for _ in 0..<3 {
            if app.buttons["setup-finish"].exists { break }
            try key(22, [])
        }
        checkStep(7)
        try key(40, [])
        XCTAssertTrue(app.buttons["Workspace 1"].waitForExistence(timeout: 6))
    }
}
