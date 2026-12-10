import XCTest

extension XCTestCase {
    // Xcode's text synthesis can discard Option in native text responders. The host
    // driver holds the modifier in the simulator HID service and releases it after key-up.
    func host(_ request: [String:Any]) throws {
        guard let session = ProcessInfo.processInfo.environment["OPAD_HID_SESSION"] else {
            throw XCTSkip("Run scripts/test-simulator.py for physical keyboard event tests.")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opad-hid-"+session)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let ack = dir.appendingPathComponent("done")
        if FileManager.default.fileExists(atPath:ack.path) { try FileManager.default.removeItem(at:ack) }
        try JSONSerialization.data(withJSONObject:request).write(to:dir.appendingPathComponent("request.json"),options:.atomic)
        let deadline = Date().addingTimeInterval(12)
        while !FileManager.default.fileExists(atPath:ack.path) && Date() < deadline { Thread.sleep(forTimeInterval:0.03) }
        XCTAssertTrue(FileManager.default.fileExists(atPath:ack.path),"Host input acknowledgement")
    }
    func key(_ usage: Int, _ modifiers: [Int] = [226]) throws {
        try host(["key":usage,"modifiers":modifiers])
    }
}

final class ShellUITests: XCTestCase {
    private let app = XCUIApplication()
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["-onboarding.completed","YES"]
        app.launchEnvironment["OPAD_TEST_WORKSPACE"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["Omarchy Menu"].waitForExistence(timeout:8))
    }

    private func capture(_ name: String) throws {
        // UIKit briefly reveals its home indicator after a touch. Capture the
        // settled shell once the system has had time to auto-hide it.
        RunLoop.current.run(until: Date(timeIntervalSinceNow:4))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format:"identifier CONTAINS %@", "-close-")).count, 0, "Headerless capture: " + name)
        let shot = XCTAttachment(screenshot:app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
        try host(["frame":name])
    }
    func testConsoleDrawerReceivesPageOutputAndClearsIt() throws {
        let fixture = try LoopbackPages()
        defer { fixture.listener.cancel() }
        wait(for:[fixture.ready],timeout:6)
        let port = try XCTUnwrap(fixture.listener.port?.rawValue)
        try key(36); try key(5)
        let url = app.textFields["URL"]
        XCTAssertTrue(url.waitForExistence(timeout:4))
        url.tap(); url.typeText("http://localhost:\(port)/console\n")
        XCTAssertTrue(app.webViews.staticTexts["Local service"].waitForExistence(timeout:8))
        try key(12)
        let filter = app.textFields["Filter"]
        XCTAssertTrue(filter.waitForExistence(timeout:4))
        XCTAssertTrue(app.staticTexts["Local development mode"].waitForExistence(timeout:4))
        for prefix in ["GET /missing 404", "GET /health 200", "Health check 200"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@",prefix)).firstMatch.waitForExistence(timeout:4))
        }
        try capture("devtools")
        app.staticTexts["Local development mode"].tap()
        app.buttons["web-console-copy"].tap()
        app.buttons["web-console-clear"].tap()
        XCTAssertFalse(app.staticTexts["Local development mode"].exists)
        filter.tap()
        try key(25,[227]) // Cmd+V into the same app verifies the actual pasteboard.
        let pasted = try XCTUnwrap(filter.value as? String)
        XCTAssertTrue(pasted.contains("[warn] Local development mode"), pasted)
        XCTAssertFalse(pasted.contains("Service started"), pasted)
        try key(41,[])
        XCTAssertTrue(filter.waitForNonExistence(timeout:4))
    }
    func testWiFiPanelMatchesBuildCapabilities() {
        app.buttons["Wi-Fi"].tap()
        #if OPAD_MANAGED_WIFI
        XCTAssertTrue(app.textFields["Network name"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Show current network name"].exists)
        #else
        XCTAssertTrue(app.staticTexts["To join a network or see its name, open Settings → Wi-Fi on your iPad."].waitForExistence(timeout: 4))
        XCTAssertFalse(app.textFields["Network name"].exists)
        XCTAssertFalse(app.buttons["Show current network name"].exists)
        #endif
    }

    func testTouchWorkspaceAndPalette() {
        app.buttons["Workspace 7"].tap()
        XCTAssertEqual(app.buttons["Workspace 7"].value as? String,"Active")
        app.buttons["Omarchy Menu"].tap()
        XCTAssertTrue(app.staticTexts["Go..."].waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["omarchy-menu-row-root.apps"].exists)
        XCTAssertTrue(app.buttons["omarchy-menu-row-root.appearance"].exists)
        app.buttons["Esc"].tap()
        app.buttons["Command palette"].tap()
        XCTAssertTrue(app.otherElements["app-grid"].waitForExistence(timeout:4))
        app.otherElements["app-grid-cell-apps.sketch"].tap()
        XCTAssertTrue(app.buttons["Pen"].waitForExistence(timeout:4))
    }

    func testWaybarContextBarAndKeybindingsCheatSheet() {
        // Workspace 1 has a focused terminal tile by default.
        let titleButton = app.buttons["waybar-tile-actions"]
        XCTAssertTrue(titleButton.waitForExistence(timeout: 4))
        titleButton.tap()
        XCTAssertTrue(app.buttons["context-bar-terminal-zoom-in"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["context-bar-terminal-zoom-out"].exists)
        XCTAssertTrue(app.buttons["context-bar-terminal-paste"].exists)
        XCTAssertTrue(app.buttons["context-bar-terminal-clear"].exists)
        // Tapping an action executes and auto-dismisses the contextual touch bar.
        app.buttons["context-bar-terminal-zoom-in"].tap()
        XCTAssertTrue(app.buttons["context-bar-terminal-zoom-in"].waitForNonExistence(timeout: 3))

        // Open categorized 2-column Keybindings cheat-sheet and test live search.
        app.buttons["Workspace 7"].tap()
        app.buttons["Omarchy Menu"].tap()
        let menuInput = app.textFields["omarchy-menu-input"]
        XCTAssertTrue(menuInput.waitForExistence(timeout: 4))
        menuInput.typeText("keybindings\n")
        let search = app.textFields["omarchy-menu-input"]
        XCTAssertTrue(app.otherElements["keybindings-menu"].waitForExistence(timeout: 4))
        search.typeText("wallpaper")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Cycle wallpaper")).firstMatch.waitForExistence(timeout: 3))
        search.typeText(XCUIKeyboardKey.escape.rawValue)
        XCTAssertTrue(app.otherElements["keybindings-menu"].waitForNonExistence(timeout: 3))
    }
    func testOptionFocusChordsDoNotInsertAccentsInURL() throws {
        try key(36) // Workspace 7
        try key(5)  // Open a browser with its address field focused
        let url = app.textFields["URL"]
        XCTAssertTrue(url.waitForExistence(timeout: 4))
        url.tap()
        try key(4, [])
        let value = try XCTUnwrap(url.value as? String)
        XCTAssertTrue(value.contains("a"))
        // With one leaf every direction is a no-op. A leaked Option press would
        // edit the focused address field instead of moving focus.
        for usage in [80, 81, 82, 79] { try key(usage) }
        XCTAssertEqual(url.value as? String, value)
    }

    func testScratchpadKeyboardToggleSwapAndReturn() throws {
        let terminal = app.buttons["scratchpad-close-terminal"]
        try key(22) // Leader+S
        XCTAssertFalse(terminal.exists)
        try capture("scratchpad")
        // Opt into headers to inspect the tile identity through the swap.
        try key(24)
        defer { try? key(24) }
        XCTAssertTrue(terminal.waitForExistence(timeout: 4))
        try key(36) // Workspace 7
        XCTAssertTrue(terminal.exists)
        try key(22)
        XCTAssertTrue(terminal.waitForNonExistence(timeout: 4))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Open command palette")).firstMatch.exists)
        try key(19) // New Pencil
        XCTAssertTrue(app.buttons["workspace-6-close-pencil"].waitForExistence(timeout: 4))
        try key(22, [226, 225])
        let pencil = app.buttons["scratchpad-close-pencil"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 4))
        try key(22)
        XCTAssertTrue(app.buttons["workspace-6-close-terminal"].waitForExistence(timeout: 4))
        try key(22)
        try key(22, [226, 225])
        XCTAssertTrue(pencil.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["workspace-6-close-pencil"].exists)
        XCTAssertTrue(app.buttons["workspace-6-close-terminal"].exists)
    }

    func testLiveLeaderChangeKeepsLeftOptionAndCommandOnlyFree() throws {
        try key(36) // A spare workspace has room for Settings.
        try key(54)
        let picker = app.segmentedControls["wm-leader"]
        XCTAssertTrue(picker.waitForExistence(timeout:4))
        picker.buttons["Right Option"].tap()
        try key(37,[226])
        XCTAssertEqual(app.buttons["Workspace 7"].value as? String,"Active")
        try key(37,[230])
        XCTAssertEqual(app.buttons["Workspace 8"].value as? String,"Active")
        try key(36,[230])
        picker.buttons["Command + Option"].tap()
        try key(37,[226])
        try key(37,[227])
        XCTAssertEqual(app.buttons["Workspace 7"].value as? String,"Active")
        try key(37,[227,226])
        XCTAssertEqual(app.buttons["Workspace 8"].value as? String,"Active")
    }

    func testWorkspaceChordsAndCollapse() throws {
        // Monocle hides a header even when the user has enabled headers.
        try key(24)
        defer { try? key(24) }
        try key(38)
        XCTAssertEqual(app.buttons["Workspace 9"].value as? String,"Active")
        try key(19)
        XCTAssertTrue(app.buttons["Close Sketch"].waitForExistence(timeout:4))
        try key(9); XCTAssertTrue(app.buttons["workspace-8-close-pencil"].waitForNonExistence(timeout:3))
        try key(9); XCTAssertTrue(app.buttons["workspace-8-close-pencil"].waitForExistence(timeout:3))
        try key(26); XCTAssertTrue(app.buttons["workspace-8-close-pencil"].waitForNonExistence(timeout: 4))
        try capture("empty-workspace")
        try key(30); XCTAssertTrue(app.buttons["Close Local terminal"].waitForExistence(timeout:3))
    }
    func testSettingsTileAndWebAddressField() throws {
        try key(37); try key(54)
        XCTAssertTrue(app.segmentedControls["wm-leader"].waitForExistence(timeout:4))
        try key(26); try key(5)
        let url = app.textFields["URL"]
        XCTAssertTrue(url.waitForExistence(timeout:4))
        try key(41,[])
        XCTAssertTrue(url.waitForNonExistence(timeout:3))
        try key(15,[227]); XCTAssertTrue(url.exists)
    }
    func testHeaderlessDefaultAndOptionUPersistsAcrossLaunches() throws {
        let close = app.buttons["workspace-0-close-terminal"]
        XCTAssertFalse(close.exists)
        try key(24)
        XCTAssertTrue(close.waitForExistence(timeout:4))
        app.terminate()
        app.launch()
        XCTAssertTrue(close.waitForExistence(timeout:8))
        try key(24)
        XCTAssertTrue(close.waitForNonExistence(timeout:4))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Omarchy Menu"].waitForExistence(timeout:8))
        XCTAssertFalse(close.exists)
    }

    func testPaletteSearchAndThemes() throws {
        try key(23,[226,224]) // Super+Ctrl+T: Themes
        app.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Tokyo Night")).firstMatch.tap()
        app.buttons["Pen"].tap()
        let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.65,dy:0.76))
        let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.75,dy:0.66))
        start.press(forDuration:0.1,thenDragTo:end)
        end.press(forDuration:0.1,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.84,dy:0.76)))
        // The outer margin exposes the stock photographic wallpaper. A flat
        // background or the placeholder logo produces only a few distinct colors.
        // XCTest may store a landscape screenshot in a portrait-backed CGImage.
        let image = app.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let normalized = UIGraphicsImageRenderer(size:image.size,format:format).image { _ in
            image.draw(at:.zero)
        }
        let shot = try XCTUnwrap(normalized.cgImage)
        let strip = try XCTUnwrap(shot.cropping(to:CGRect(x:2, y:shot.height/8, width:1, height:shot.height*3/4)))
        let context = try XCTUnwrap(CGContext(data:nil,width:1,height:strip.height,bitsPerComponent:8,bytesPerRow:4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(strip,in:CGRect(x:0,y:0,width:1,height:strip.height))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to:UInt32.self)
        XCTAssertGreaterThan(Set(UnsafeBufferPointer(start:pixels,count:strip.height)).count,20)
        try capture("tokyo-night")
        try key(44)
        let search = app.textFields["omarchy-menu-input"]
        XCTAssertTrue(search.waitForExistence(timeout:4))
        try capture("app-grid")
        search.tap(); search.typeText("sketch")
        XCTAssertTrue(app.otherElements["app-grid-cell-apps.sketch"].waitForExistence(timeout:3))
        try key(47,[224])
        XCTAssertTrue(search.waitForNonExistence(timeout:3))
        try key(44)
        XCTAssertTrue(search.waitForExistence(timeout:4))
        try key(55,[227])
        XCTAssertTrue(search.waitForNonExistence(timeout:3))
        try key(23,[226,224]) // Super+Ctrl+T: Themes
        app.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Rose Pine")).firstMatch.tap()
        try capture("rose-pine")
        try key(23,[226,224]) // Super+Ctrl+T: Themes
        app.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Tokyo Night")).firstMatch.tap()
    }
}
