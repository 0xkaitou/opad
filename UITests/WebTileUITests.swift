import Network
import XCTest

final class LoopbackPages {
    let scrolled = XCTestExpectation(description:"Source page scrolled")
    let listener: NWListener
    let ready = XCTestExpectation(description:"Loopback HTTP fixture ready")
    let queue = DispatchQueue(label:"web-tile-fixture")

    init() throws {
        let tcp = NWParameters.tcp
        tcp.requiredLocalEndpoint = .hostPort(host:.ipv4(.loopback),port:.any)
        listener = try NWListener(using:tcp)
        listener.stateUpdateHandler = { [ready] state in
            switch state {
            case .ready: ready.fulfill()
            case .failed(let error): XCTFail("Fixture listener failed: " + error.localizedDescription); ready.fulfill()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] peer in self?.serve(peer) }
        listener.start(queue:queue)
    }
    private func serve(_ peer: NWConnection) {
        peer.start(queue:queue)
        peer.receive(minimumIncompleteLength:1,maximumLength:8192) { bytes,_,_,error in
            guard let bytes, error == nil else { peer.cancel(); return }
            let request = String(decoding:bytes,as:UTF8.self)
            print("Fixture request:", request.components(separatedBy:"\r\n").first ?? "")
            if request.hasPrefix("GET /scrolled ") { self.scrolled.fulfill() }
            let page: String
            if request.hasPrefix("GET /console ") {
                page = """
                <!doctype html><title>Local service</title><main><h1>Local service</h1>
                <p>Listening on the development server.</p></main>
                <script>console.info("Service started"); console.warn("Local development mode");
                fetch("/missing"); fetch("/health").then(r => console.log("Health check", r.status));</script>
                """
            } else if request.hasPrefix("GET /child ") {
                page = """
                <!DOCTYPE html><html><head><style>html{background-color:rgb(61,62,63)}</style>
                <script>document.title="Author background "+getComputedStyle(document.documentElement).backgroundColor;</script>
                </head><body><h1>Second tile fixture</h1></body></html>
                """
            } else {
                page = """
                <!DOCTYPE html><html><head><script>
                // This parser-blocking page script runs before the body exists.
                const first=getComputedStyle(document.documentElement);
                document.title="First paint "+first.colorScheme+" "+first.backgroundColor;
                fetch('/report?paint='+encodeURIComponent(document.title));
                </script></head><body>
                <a href="/child" target="_blank">Open second tile</a><p id="scheme"></p>
                <div style="height:300vh"></div><script>
                addEventListener('scroll',()=>fetch('/scrolled'),{once:true});
                </script>
                <script>
                function report(){
                  const p=document.getElementById("scheme"), value="Live scheme "+getComputedStyle(document.documentElement).colorScheme;
                  if(p.textContent!==value)p.textContent=value;
                }
                report();
                new MutationObserver(report).observe(document.documentElement,{subtree:true,childList:true,characterData:true});
                </script></body></html>
                """
            }
            let body = Data(page.utf8)
            let status = request.hasPrefix("GET /missing ") ? "404 Not Found" : "200 OK"
            var data = Data("HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
            data.append(body)
            peer.send(content:data,completion:.contentProcessed { _ in peer.cancel() })
        }
    }
}

final class WebTileUITests: XCTestCase {
    func testDocumentStartThemeAndNewWindowInTilingShell() throws {
        continueAfterFailure = false
        let fixture = try LoopbackPages()
        defer { fixture.listener.cancel() }
        wait(for:[fixture.ready],timeout:6)
        let port = try XCTUnwrap(fixture.listener.port?.rawValue)
        let app = XCUIApplication()
        app.launchArguments = ["-onboarding.completed","YES","-theme.id","builtin:tokyo-night","-chrome.headers","YES"]
        app.launchEnvironment["OPAD_TEST_WORKSPACE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let workspace = app.buttons["Workspace 7"]
        XCTAssertTrue(workspace.waitForExistence(timeout:8))
        workspace.tap()
        app.buttons["Command palette"].tap()
        app.otherElements["app-grid-cell-apps.browser"].tap()
        let field = app.textFields["URL"]
        XCTAssertTrue(field.waitForExistence(timeout:4))
        field.tap()
        field.typeText("http://localhost:\(port)/\n")
        let first = app.buttons["Close First paint dark rgb(26, 27, 38)"]
        XCTAssertTrue(first.waitForExistence(timeout:12), "The first page script should already see Tokyo Night's canvas background.")
        let link = app.webViews.links["Open second tile"]
        XCTAssertTrue(link.waitForExistence(timeout:4))
        link.tap()
        XCTAssertTrue(app.buttons["Close Author background rgb(61, 62, 63)"].waitForExistence(timeout:8))
        XCTAssertTrue(first.exists, "Opening target=_blank must preserve the source tile.")
        XCTAssertEqual(app.buttons.matching(identifier:"workspace-6-close-web").count,2)
        app.buttons["Themes"].tap()
        app.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Rose Pine")).firstMatch.tap()
        XCTAssertTrue(app.webViews.staticTexts["Live scheme light"].waitForExistence(timeout:5))
    }

    func testUnfocusedWebWheelAndPointerFocusSetting() throws {
        continueAfterFailure = false
        let fixture = try LoopbackPages()
        defer { fixture.listener.cancel() }
        wait(for:[fixture.ready],timeout:6)
        let port = try XCTUnwrap(fixture.listener.port?.rawValue)
        let app = XCUIApplication()
        app.launchArguments = ["-onboarding.completed","YES","-theme.id","builtin:tokyo-night","-chrome.headers","YES"]
        app.launchEnvironment["OPAD_TEST_WORKSPACE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        app.buttons["Workspace 7"].tap()
        func command(_ name: String) {
            app.buttons["Command palette"].tap()
            app.otherElements[name].tap()
        }
        command("app-grid-cell-apps.browser")
        let field = app.textFields["URL"]
        field.tap()
        field.typeText("http://localhost:\(port)/\n")
        let link = app.webViews.links["Open second tile"]
        XCTAssertTrue(link.waitForExistence(timeout:12))
        link.tap()
        let child = app.buttons["Close Author background rgb(61, 62, 63)"]
        let source = app.buttons["Close First paint dark rgb(26, 27, 38)"]
        XCTAssertTrue(child.waitForExistence(timeout:8))
        XCTAssertEqual(child.value as? String,"Focused")
        // Scrolling removes the link from WebKit's accessibility tree. Bind the
        // wheel gesture to its current screen position, independent of that link.
        let target = link.frame
        let screen = app.frame
        let point = app.coordinate(withNormalizedOffset: CGVector(
            dx: (target.midX - screen.minX) / screen.width,
            dy: (target.midY - screen.minY) / screen.height))
        point.hover()
        XCTAssertEqual(child.value as? String,"Focused")
        point.scroll(byDeltaX:0,deltaY:-400)
        wait(for:[fixture.scrolled],timeout:5)
        XCTAssertEqual(child.value as? String,"Focused")
        app.buttons["Workspace 8"].tap()
        command("Settings / Hosts")
        let follow = app.switches["Focus follows pointer"]
        // The first-run status rows precede the pointer settings in this form.
        let form = app.scrollViews["settings-form"]
        for _ in 0..<4 where !follow.isHittable {
            form.swipeUp()
        }
        XCTAssertTrue(follow.isHittable)
        follow.coordinate(withNormalizedOffset:CGVector(dx:0.95,dy:0.5)).tap()
        XCTAssertEqual(follow.value as? String,"1")
        // Keep using the pointer after enabling the setting. A touch hides the iPad cursor.
        app.buttons["Workspace 7"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        // Anchor the synthesized pointer to the visible WKWebView. An offset
        // from the app's origin may resolve to the window corner on iPadOS.
        func hoverDocument(under header: XCUIElement) throws {
            let frame = header.frame
            let document = try XCTUnwrap(app.webViews.allElementsBoundByIndex.first { web in
                web.frame.contains(CGPoint(x: frame.midX, y: frame.maxY + 40))
            })
            let target = document.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.25))
            target.hover()
            // A one-point horizontal wheel packet delivers a positioned UIKit
            // pointer-region entry even when XCTest leaves its cursor at (0, 0).
            // Neither fixture scrolls horizontally, and no tile is clicked.
            target.scroll(byDeltaX: 1, deltaY: 0)
            let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Focused"), object: header)
            XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 4), .completed)
        }
        try hoverDocument(under: source)
        XCTAssertNotEqual(child.value as? String, "Focused")
        try hoverDocument(under: child)
        XCTAssertNotEqual(source.value as? String, "Focused")
    }
}
