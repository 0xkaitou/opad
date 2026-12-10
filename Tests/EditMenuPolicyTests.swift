import XCTest
import UIKit

/// The iPadOS callout kill (Paste | Speak | Look Up | Writing Tools), the Xpra tile's URL options and its reconnect
/// instead of Xpra's login page, and the transient-clipboard ledger dictation uses.
final class EditMenuPolicyTests: XCTestCase {
    func testTerminalAndRemoteDisplayStripEveryCalloutGroup() {
        for surface in [EditMenuPolicy.Surface.terminal, .remoteDisplay] {
            let removed = EditMenuPolicy.removedMenus(for: surface)
            for menu in [UIMenu.Identifier.speech, .lookup, .share, .autoFill, .standardEdit] {
                XCTAssertTrue(removed.contains(menu), "\(surface) keeps \(menu.rawValue)")
            }
        }
    }

    func testWebPagesKeepEditAndAutoFill() {
        let removed = EditMenuPolicy.removedMenus(for: .webPage)
        XCTAssertEqual(Set(removed), [.speech, .lookup])
        XCTAssertFalse(removed.contains(.autoFill), "Password AutoFill stays on login fields")
        XCTAssertFalse(removed.contains(.standardEdit))
    }

    func testTheCalloutIsRefusedButCommandsStay() {
        for surface in [EditMenuPolicy.Surface.terminal, .remoteDisplay] {
            for selector in ["copy:", "paste:", "cut:", "selectAll:", "_accessibilitySpeak:", "_define:", "_share:",
                             "_translate:", "showWritingTools:", "captureTextFromCamera:", "_lookup:"] {
                XCTAssertTrue(EditMenuPolicy.refuses(selector, on: surface, fromCommand: false), "\(surface) \(selector)")
            }
            for selector in ["copy:", "paste:", "cut:", "selectAll:"] {
                XCTAssertFalse(EditMenuPolicy.refuses(selector, on: surface, fromCommand: true), "Cmd+\(selector) works")
            }
            XCTAssertFalse(EditMenuPolicy.refuses("becomeFirstResponder", on: surface, fromCommand: false))
        }
        for selector in ["copy:", "paste:", "cut:", "selectAll:", "captureTextFromCamera:", "_autofill:"] {
            XCTAssertFalse(EditMenuPolicy.refuses(selector, on: .webPage, fromCommand: false), "page keeps \(selector)")
        }
        for selector in ["_accessibilitySpeak:", "_define:", "_translate:", "showWritingTools:", "_lookup:"] {
            XCTAssertTrue(EditMenuPolicy.refuses(selector, on: .webPage, fromCommand: false), "page drops \(selector)")
        }
    }

    func testTheRemoteDisplayStyleKillsCalloutAndSelection() {
        for rule in ["-webkit-touch-callout: none", "-webkit-user-select: none", "user-select: none", "canvas"] {
            XCTAssertTrue(EditMenuPolicy.remoteDisplayCSS.contains(rule), rule)
        }
        XCTAssertTrue(EditMenuPolicy.remoteDisplayStyleScript.contains("-webkit-touch-callout: none"))
        XCTAssertFalse(EditMenuPolicy.remoteDisplayStyleScript.contains("\\("), "interpolated")
    }

    func testXpraURLCarriesTheHardeningOptions() throws {
        let response = HostStreamResponse(port: 52000, token: "0123456789abcdef", backend: .xpra)
        let url = try XCTUnwrap(RemoteDisplayURLPolicy.streamURL(localPort: 52000, response: response))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
        XCTAssertEqual(query["token"], "0123456789abcdef")
        XCTAssertEqual(query["sharing"], "false")
        XCTAssertEqual(query["reconnect"], "true")
        for off in ["swap_keys", "sound", "clipboard_poll", "file_transfer", "printing", "notifications", "bell", "floating_menu"] {
            XCTAssertEqual(query[off], "false", off)
        }
        XCTAssertEqual(items.filter { $0.name == "floating_menu" }.count, 1)
        let kasm = try XCTUnwrap(RemoteDisplayURLPolicy.streamURL(localPort: 52000, response: HostStreamResponse(port: 52000, token: "0123456789abcdef", backend: .kasm)))
        XCTAssertFalse(kasm.absoluteString.contains("swap_keys"), "Xpra only")
    }

    func testXpraLoginPageIsNeverShown() {
        XCTAssertTrue(RemoteDisplayURLPolicy.isXpraLoginPage(URL(string: "http://127.0.0.1:52000/connect.html?disconnect=x")))
        XCTAssertTrue(RemoteDisplayURLPolicy.isXpraLoginPage(URL(string: "http://127.0.0.1:52000/Connect.html")))
        XCTAssertFalse(RemoteDisplayURLPolicy.isXpraLoginPage(URL(string: "http://127.0.0.1:52000/?token=t")))
        XCTAssertFalse(RemoteDisplayURLPolicy.isXpraLoginPage(URL(string: "https://example.org/connect.html")), "loopback only")
        XCTAssertFalse(RemoteDisplayURLPolicy.isXpraLoginPage(nil))
        XCTAssertEqual((0..<6).map { RemoteDisplayURLPolicy.reconnectDelay(attempt: $0) }, [0.5, 1, 2, 4, 4, 4])
        XCTAssertEqual(RemoteDisplayURLPolicy.reconnectDelay(attempt: -3), 0.5)
        XCTAssertEqual(RemoteDisplayURLPolicy.reconnectDelay(attempt: 1000), 4)
    }

    func testTheTransientLedgerRemembersOnlyRecentWrites() {
        var ledger = TransientChangeLedger()
        XCTAssertFalse(ledger.contains(1))
        ledger.mark(1); ledger.mark(1)
        XCTAssertEqual(ledger.counts, [1])
        for count in 2...40 { ledger.mark(count) }
        XCTAssertEqual(ledger.counts.count, TransientChangeLedger.limit)
        XCTAssertFalse(ledger.contains(1))
        XCTAssertTrue(ledger.contains(40))
        XCTAssertEqual(TransientClipboard.lifetime, 5)
    }
}
