import XCTest

final class WebContextMenuTests: XCTestCase {
    private func items(_ hit: WebContextMenu.Hit, back: Bool = false, forward: Bool = false,
                       paste: Bool = true) -> [WebContextMenu.Item] {
        WebContextMenu.items(for: hit, canGoBack: back, canGoForward: forward, canPaste: paste)
    }

    func testATextFieldGetsTheEditActions() {
        XCTAssertEqual(items(.init(editable: true)), [.paste, .selectAll])
        XCTAssertEqual(items(.init(editable: true, selection: "hi")), [.cut, .copy, .paste, .selectAll])
        XCTAssertEqual(items(.init(editable: true, selection: "hi"), paste: false), [.cut, .copy, .selectAll])
    }

    func testAPasswordFieldNeverCopiesOrCuts() {
        XCTAssertEqual(items(.init(editable: true, secret: true, selection: "hunter2")), [.paste, .selectAll])
    }

    func testASelectionOnThePageCopies() {
        XCTAssertEqual(items(.init(selection: "words")), [.copy, .selectAll])
    }

    func testALinkGetsItsOwnActions() {
        XCTAssertEqual(items(.init(link: "https://example.com/a")), [.openLink, .openInNewTile, .copyLink])
        XCTAssertEqual(items(.init(selection: "a", link: "https://example.com/a")),
                       [.openLink, .openInNewTile, .copyLink, .copy, .selectAll])
    }

    func testThePageItselfGetsNavigation() {
        XCTAssertEqual(items(.init()), [.reload, .copyPageURL])
        XCTAssertEqual(items(.init(), back: true, forward: true), [.back, .forward, .reload, .copyPageURL])
        XCTAssertEqual(items(.init(), back: true), [.back, .reload, .copyPageURL])
    }

    func testAnImageGetsCopyAndOpenActions() {
        XCTAssertEqual(items(.init(image: "https://example.com/pic.png")),
                       [.copyImage, .openImageInNewTile, .copyImageURL])
        XCTAssertEqual(items(.init(image: "data:image/png;base64,AA==")), [.copyImage])
        XCTAssertEqual(items(.init(link: "https://example.com/post", image: "https://example.com/pic.png")),
                       [.openLink, .openInNewTile, .copyLink, .copyImage, .openImageInNewTile, .copyImageURL])
    }

    func testTitles() {
        XCTAssertEqual(WebContextMenu.Item.allCases.map(\.title),
                       ["Cut", "Copy", "Paste", "Select All", "Open Link", "Open in New Tile", "Copy Link",
                        "Copy Image", "Open Image in New Tile", "Copy Image Address", "Back",
                        "Forward", "Reload", "Copy Page URL"])
    }

    func testOnlyWebLinksOpen() {
        XCTAssertNotNil(WebContextMenu.openableLink("https://example.com/"))
        XCTAssertNotNil(WebContextMenu.openableLink("http://example.com/x"))
        XCTAssertNil(WebContextMenu.openableLink("javascript:alert(1)"))
        XCTAssertNil(WebContextMenu.openableLink("data:text/html,hi"))
        XCTAssertNil(WebContextMenu.openableLink(nil))
    }

    func testParseAndPlace() throws {
        let hit = try XCTUnwrap(WebContextMenu.parse(["x": 110, "y": 60, "ox": 10, "oy": 20, "w": 500, "editable": true,
                                                      "secret": false, "selection": "abc", "link": ""]))
        XCTAssertTrue(hit.editable)
        XCTAssertNil(hit.link, "an empty link is no link")
        XCTAssertEqual(hit.selection, "abc")
        XCTAssertEqual(WebContextMenu.point(of: hit, viewWidth: 1000), CGPoint(x: 200, y: 80), "CSS px to view points")
        XCTAssertNil(WebContextMenu.parse("nope"))
    }

    func testAppleEditMenuStaysAwayOnlyRightAfterASecondaryPress() {
        XCTAssertTrue(WebContextMenu.quietsEditMenu(secondaryAt: 100, now: 100.5, fromCommand: false))
        XCTAssertFalse(WebContextMenu.quietsEditMenu(secondaryAt: 100, now: 100.5, fromCommand: true), "Cmd+C / V / X / A stay")
        XCTAssertFalse(WebContextMenu.quietsEditMenu(secondaryAt: nil, now: 100.5, fromCommand: false), "a plain press keeps the menu")
        XCTAssertFalse(WebContextMenu.quietsEditMenu(secondaryAt: 100, now: 100 + WebContextMenu.quietWindow, fromCommand: false))
    }

    func testTheScriptRespectsThePagesOwnMenu() {
        XCTAssertTrue(WebContextMenu.script.contains("e.defaultPrevented"))
        XCTAssertTrue(WebContextMenu.script.contains("e.preventDefault()"))
        XCTAssertTrue(WebContextMenu.script.contains("-webkit-touch-callout: none"))
        XCTAssertTrue(WebContextMenu.script.contains("isTrusted"))
        XCTAssertTrue(WebContextMenu.script.contains(WebContextMenu.handlerName))
    }
}
