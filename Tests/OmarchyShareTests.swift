import CoreGraphics
import Foundation
import XCTest

final class OmarchyShareTests: XCTestCase {
    func testMagicDropParseDevicesAndMergePrefersMagicDropOverSFTP() throws {
        let json = """
        {
          "self": "host-alpha",
          "devices": [
            {"name": "host-alpha", "address": "100.64.0.10", "url": "http://100.64.0.10:8488", "os": "linux", "self": true},
            {"name": "laptop-beta", "address": "100.64.0.20", "url": "http://100.64.0.20:8488", "os": "macOS", "self": false},
            {"name": "phone-gamma", "address": "192.168.1.44", "url": "http://192.168.1.44:8488", "os": "android", "self": false},
            {"name": "this-ipad", "address": "100.64.0.99", "url": "http://100.64.0.99:8488", "os": "ios", "self": false}
          ]
        }
        """
        let peers = MagicDropProtocol.parseDevicesJSON(Data(json.utf8))
        XCTAssertEqual(peers.count, 4)

        let alphaHost = Host(name: "alpha", hostname: "100.64.0.10", username: "dev")
        let sftpOnly = Host(name: "backup-box", hostname: "192.0.2.50", username: "dev")

        let merged = ShareDeviceDestination.merge(
            magicDropPeers: peers,
            sftpHosts: [alphaHost, sftpOnly],
            selfAddresses: ["100.64.0.99"]
        )
        XCTAssertEqual(merged.map(\.name), ["alpha", "laptop-beta", "phone-gamma", "backup-box"])
        XCTAssertEqual(merged[0].detailLabel, "Tailscale")
        XCTAssertEqual(merged[0].sftpHostID, alphaHost.id)
        XCTAssertEqual(merged[2].detailLabel, "Wi-Fi")
        XCTAssertEqual(merged[3].detailLabel, "SFTP")
    }

    func testMagicDropDropRequestAndReceiptParsing() throws {
        let req = try XCTUnwrap(MagicDropProtocol.dropRequest(baseURL: "http://100.64.0.10:8488", filename: "Sunset Lake.png", contentLength: 4096))
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Open-Garden"), "1")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Drop-Filename"), "Sunset Lake.png")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Length"), "4096")
        XCTAssertTrue(req.url?.absoluteString.contains("/v1/drop?name=Sunset%20Lake.png") == true)

        let okJSON = Data(#"{"status":"saved","saved":"Sunset Lake.png","path":"/tmp/Sunset Lake.png","size":4096,"sha256":"abc123","to":"alpha"}"#.utf8)
        let receipt = try XCTUnwrap(MagicDropProtocol.parseDropReceipt(okJSON))
        XCTAssertEqual(receipt.saved, "Sunset Lake.png")
        XCTAssertEqual(receipt.size, 4096)
        XCTAssertEqual(receipt.to, "alpha")

        let errJSON = Data(#"{"error":"disk full"}"#.utf8)
        XCTAssertNil(MagicDropProtocol.parseDropReceipt(errJSON))
    }

    func testPayloadSummarySingleAndMultiFile() {
        let one = [SharePayloadSummary.Descriptor(name: "IMG_001.HEIC", isDirectory: false, size: 2_900_000)]
        XCTAssertEqual(SharePayloadSummary.title(for: one), "IMG_001.HEIC")
        XCTAssertEqual(SharePayloadSummary.subtitle(for: one, mode: "Share"), "2.9 MB · Share")

        let many = [
            SharePayloadSummary.Descriptor(name: "a.png", isDirectory: false, size: 1000),
            SharePayloadSummary.Descriptor(name: "b.png", isDirectory: false, size: 2500),
        ]
        XCTAssertEqual(SharePayloadSummary.title(for: many), "2 files")
        XCTAssertEqual(SharePayloadSummary.subtitle(for: many, mode: "Guest Drop"), "3.5 KB · Guest Drop")

        let mixed = many + [SharePayloadSummary.Descriptor(name: "Folder", isDirectory: true, size: nil)]
        XCTAssertEqual(SharePayloadSummary.title(for: mixed), "3 items")
    }

    func testAnchoredPopoverLayoutClampsFlipsAndCentersNarrow() {
        let stage = CGRect(x: 0, y: 0, width: 700, height: 600)
        let card = CGSize(width: 300, height: 280)

        // Plenty of room to the right -> opens right of click.
        let right = SharePopoverLayout.origin(anchor: CGPoint(x: 120, y: 100), cardSize: card, stage: stage)
        XCTAssertEqual(right.x, 128)
        XCTAssertEqual(right.y, 100)

        // Near right edge -> flips to the left of click.
        let flipped = SharePopoverLayout.origin(anchor: CGPoint(x: 600, y: 100), cardSize: card, stage: stage)
        XCTAssertLessThan(flipped.x + card.width, 600)
        XCTAssertGreaterThanOrEqual(flipped.x, SharePopoverLayout.edgeInset)

        // Near bottom edge -> slides up to stay strictly inside stage.
        let clampedY = SharePopoverLayout.origin(anchor: CGPoint(x: 120, y: 550), cardSize: card, stage: stage)
        XCTAssertLessThanOrEqual(clampedY.y + card.height, stage.maxY - SharePopoverLayout.edgeInset + 0.01)

        // Narrow tile -> centers cleanly.
        let narrow = CGRect(x: 0, y: 0, width: 320, height: 600)
        let centered = SharePopoverLayout.origin(anchor: CGPoint(x: 40, y: 80), cardSize: CGSize(width: 280, height: 240), stage: narrow)
        XCTAssertEqual(centered.x, 20, accuracy: 0.5)
        XCTAssertEqual(centered.y, 180, accuracy: 0.5)
    }

    func testGuestDropRouterServesHTMLAndDownloadAndEnforcesTokenAndExpiry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("guest-router-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("photo.png")
        try Data("PNGDATA".utf8).write(to: file)

        let lock = NSLock()
        var events: [GuestDropRouter.Event] = []
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let router = GuestDropRouter(
            token: "deadbeef1234",
            entries: [GuestDropRouter.Entry(name: "photo.png", url: file, size: 7)],
            expiresAt: now.addingTimeInterval(300)
        ) { ev in
            lock.withLock { events.append(ev) }
        }

        // Wrong token -> 404
        let wrong = router.handle(HTTPRequest(method: "GET", target: "/guest/wrongtoken", headers: [:], body: Data()), now: now)
        XCTAssertEqual(wrong.status, 404)

        // Valid landing page -> 200 HTML + .pageOpened event
        let page = router.handle(HTTPRequest(method: "GET", target: "/guest/deadbeef1234", headers: [:], body: Data()), now: now)
        XCTAssertEqual(page.status, 200)
        XCTAssertTrue(String(decoding: page.body, as: UTF8.self).contains("photo.png"))

        // Valid download -> 200 bytes + attachment header + .fileDownloaded event
        let dl = router.handle(HTTPRequest(method: "GET", target: "/guest/deadbeef1234/download/0", headers: [:], body: Data()), now: now)
        XCTAssertEqual(dl.status, 200)
        XCTAssertEqual(dl.body, Data("PNGDATA".utf8))
        XCTAssertEqual(dl.headers["Content-Disposition"], #"attachment; filename="photo.png""#)
        XCTAssertEqual(events, [.pageOpened, .fileDownloaded("photo.png")])

        // Expired -> 410 Gone
        let expired = router.handle(HTTPRequest(method: "GET", target: "/guest/deadbeef1234", headers: [:], body: Data()), now: now.addingTimeInterval(301))
        XCTAssertEqual(expired.status, 410)

        // POST -> 405 Method Not Allowed (download-only)
        let post = router.handle(HTTPRequest(method: "POST", target: "/guest/deadbeef1234", headers: [:], body: Data()), now: now)
        XCTAssertEqual(post.status, 405)
    }

    func testShareLegibilityContrastCheck() {
        // Low contrast accent on white background falls back to foreground.
        XCTAssertTrue(ShareLegibility.prefersForegroundOverAccent(accent: (0.85, 0.85, 0.85), background: (1, 1, 1)))
        // High contrast Tokyo Night blue accent on dark bg keeps accent.
        XCTAssertFalse(ShareLegibility.prefersForegroundOverAccent(accent: (0.48, 0.64, 0.97), background: (0.10, 0.11, 0.15)))
    }

    func testFilesCommandMultiSelectKeys() {
        XCTAssertEqual(FilesKey(key: .char("a"), modifiers: .command).command, .selectAll)
        XCTAssertEqual(FilesKey(key: .up, modifiers: .shift).command, .extendUp)
        XCTAssertEqual(FilesKey(key: .down, modifiers: .shift).command, .extendDown)
    }

    func testOmarchyMenuHasNoSuperSpaceShareTrigger() {
        let ctx = OmarchyMenuContext(
            webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true,
            animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false,
            scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo,
            fontSizeDelta: 0, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil
        )
        let root = OmarchyMenuCatalog.buildRoot(context: ctx)
        let trigger = root.children?.first { $0.id == "root.trigger" }
        XCTAssertNotNil(trigger)
        XCTAssertFalse(trigger?.children?.contains(where: { $0.id == "trigger.share" }) ?? true,
                       "Super+Space -> Trigger -> Share must stay removed")
    }
}
