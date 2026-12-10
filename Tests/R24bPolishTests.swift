import XCTest

/// R24b P2 polish: tile header sizes, Keybindings card, Shields popover and the no-host TUI message.
final class R24bPolishTests: XCTestCase {


    // n-N9: filtering never shrinks the card, so the search box stays put
    func testKeybindingsCardHoldsItsHeightWhileFiltering() {
        var settled: CGFloat = 0
        settled = KeybindingsSheetLayout.settled(settled, content: 900)
        let full = KeybindingsSheetLayout.height(settled: settled, content: 900, cap: 600)
        settled = KeybindingsSheetLayout.settled(settled, content: 60)
        let filtered = KeybindingsSheetLayout.height(settled: settled, content: 60, cap: 600)
        XCTAssertEqual(full, 600)
        XCTAssertEqual(filtered, full, "typing \"cycle\" keeps the card the same height")
        XCTAssertEqual(KeybindingsSheetLayout.height(settled: 0, content: 10, cap: 600), KeybindingsSheetLayout.minimum)
    }

    // w-NEW-3
    func testShieldsHostWrapsOnItsOwnLine() {
        XCTAssertGreaterThanOrEqual(ShieldsPopoverLayout.hostLines, 2)
        XCTAssertEqual(ShieldsPopoverLayout.maxWidth, 320)
    }

    // t-N4: a restored About tile with no host names the app, not the shell wrapper
    func testTUIDisplayNameNeverShowsTheShellWrapper() {
        let catalog = [TUIAppEntry(name: "Fastfetch", command: TUIAppCatalog.fastfetchCommand),
                       TUIAppEntry(name: "Activity Monitor", command: "btop")]
        XCTAssertEqual(TUICommandBuilder.displayName(command: TUIAppCatalog.fastfetchCommand, title: "About", catalog: catalog), "About")
        XCTAssertEqual(TUICommandBuilder.displayName(command: TUIAppCatalog.fastfetchCommand, title: nil, catalog: catalog), "Fastfetch")
        XCTAssertEqual(TUICommandBuilder.displayName(command: "btop", title: "  ", catalog: catalog), "Activity Monitor")
        XCTAssertEqual(TUICommandBuilder.displayName(command: "lazygit --x", title: nil, catalog: catalog), "lazygit")
        XCTAssertFalse(TUICommandBuilder.displayName(command: TUIAppCatalog.fastfetchCommand, title: nil, catalog: []).contains("stty"))
    }
}
