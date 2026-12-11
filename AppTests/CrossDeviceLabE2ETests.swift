import CryptoKit
import SwiftUI
import UIKit
import XCTest
@testable import OPad

/// On-demand Cross-Device E2E Lab tests invoked by `scripts/cross-device-lab.sh`.
/// Skips automatically during ordinary unit-test runs unless `OPAD_LAB_DIR` is set.
@MainActor
final class CrossDeviceLabE2ETests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private func requireLabDir() throws -> URL {
        guard let raw = env["OPAD_LAB_DIR"], !raw.isEmpty else {
            throw XCTSkip("Cross-device lab inactive (set OPAD_LAB_DIR via scripts/cross-device-lab.sh)")
        }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func writeReceipt(_ name: String, payload: [String: Any], in labDir: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: labDir.appendingPathComponent(name), options: .atomic)
    }

    private func captureProof(_ filename: String, view: AnyView) async {
        guard let proofRaw = env["OPAD_LAB_PROOF_DIR"], !proofRaw.isEmpty else { return }
        let proofDir = URL(fileURLWithPath: proofRaw, isDirectory: true)
        try? FileManager.default.createDirectory(at: proofDir, withIntermediateDirectories: true)

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else { return }
        let host = UIHostingController(rootView: view)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        window.rootViewController = host
        window.windowLevel = .alert + 1
        window.makeKeyAndVisible()
        try? await Task.sleep(for: .milliseconds(450))
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let png = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }.pngData()
        window.isHidden = true
        window.rootViewController = nil
        if let png {
            try? png.write(to: proofDir.appendingPathComponent(filename), options: .atomic)
        }
    }

    // MARK: - 1. Universal Clipboard E2E (Real opad-clip <-> Public OPad)

    func testClipboardTwoWaySyncWithRealOPadClip() async throws {
        let labDir = try requireLabDir()
        guard let clipURL = env["OPAD_LAB_CLIP_URL"], !clipURL.isEmpty,
              let token = env["OPAD_LAB_CLIP_TOKEN"], !token.isEmpty else {
            throw XCTSkip("Clipboard lab env not provided")
        }

        let cfg = ClipboardSyncConfig(enabled: true, endpointURL: clipURL, token: token, pollIntervalMs: 1000)
        let client = ClipboardSyncClient(config: cfg)
        let endpoint = try XCTUnwrap(cfg.endpoint)

        // 1. Computer -> OPad (Text): host pushed unique text into opad-clip
        let expectedText = env["OPAD_LAB_CLIP_HOST_TEXT"] ?? "opad-e2e-from-computer"
        let pulledText = try await client.latest()
        XCTAssertEqual(pulledText?.kind, .text)
        XCTAssertEqual(pulledText.map { String(decoding: $0.data, as: UTF8.self) }, expectedText)

        // 2. Computer -> OPad (PNG Image): push real 1x1 PNG to opad-clip as peer, pull back via OPad client
        let samplePNG = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x60, 0x00, 0x00, 0x00,
            0x02, 0x00, 0x01, 0xE2, 0x21, 0xBC, 0x33, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82
        ])
        let pngAt = Int64(Date().timeIntervalSince1970 * 1000) + 100
        let pushedPNG = await client.push(ClipPayload(kind: .image, data: samplePNG, at: pngAt), to: endpoint, source: .copy)
        XCTAssertTrue(pushedPNG, "PNG push to opad-clip failed")
        let pulledPNG = try await client.latest()
        XCTAssertEqual(pulledPNG?.kind, .image)
        XCTAssertEqual(pulledPNG?.data, samplePNG)

        // 3. OPad -> Computer (Text): push unique text from OPad and verify opad-clip serves exact bytes
        let fromIPad = "opad-e2e-from-ipad-\(UUID().uuidString.prefix(8))"
        let ipadData = Data(fromIPad.utf8)
        let textAt = Int64(Date().timeIntervalSince1970 * 1000) + 200
        let pushedText = await client.push(ClipPayload(kind: .text, data: ipadData, at: textAt), to: endpoint, source: .copy)
        XCTAssertTrue(pushedText, "Text push from OPad to opad-clip failed")
        let verified = try await client.latest()
        XCTAssertEqual(verified?.kind, .text)
        XCTAssertEqual(verified?.data, ipadData)

        // 4. Wrong bearer token rejected with HTTP 401
        let badClient = ClipboardSyncClient(config: ClipboardSyncConfig(enabled: true, endpointURL: clipURL, token: "wrong-token"))
        let (_, badHTTP) = try await badClient.transport(badClient.request("GET", base: endpoint, path: "/v1/clip/latest"))
        XCTAssertEqual(badHTTP.statusCode, 401)

        // Capture clean Public OPad proof screenshot of Universal Clipboard Settings
        let wm = WindowManager()
        wm.config.clipboardSync = cfg
        wm.clipboardSync.config = cfg
        wm.choose("builtin:kanagawa")
        await captureProof("clipboard-settings.png", view: AnyView(SettingsForm(wm: wm)))

        try writeReceipt("receipt-clipboard.json", payload: [
            "ok": true,
            "computerToOPadText": expectedText,
            "computerToOPadPngSha256": sha256Hex(samplePNG),
            "opadToComputerText": fromIPad,
            "opadToComputerSha256": sha256Hex(ipadData),
            "wrongTokenStatus": badHTTP.statusCode
        ], in: labDir)
    }

    // MARK: - 2. Universal File Explorer — WebDAV + real macOS mount_webdav

    func testWebDAVMountAndReadWriteFromMacOS() async throws {
        let labDir = try requireLabDir()
        guard let portStr = env["OPAD_LAB_WEBDAV_PORT"], let port = Int(portStr),
              let token = env["OPAD_LAB_WEBDAV_TOKEN"], !token.isEmpty else {
            throw XCTSkip("WebDAV lab env not provided")
        }

        let wm = WindowManager()
        wm.choose("builtin:kanagawa")
        let docs = FileServerController.documents
        let ipadFileName = "from-ipad-webdav.txt"
        let macFileName = "from-mac-finder.txt"
        let ipadFileURL = docs.appendingPathComponent(ipadFileName)
        let macFileURL = docs.appendingPathComponent(macFileName)
        defer {
            wm.fileServer.config = FileServerConfig(enabled: false)
            try? FileManager.default.removeItem(at: ipadFileURL)
            try? FileManager.default.removeItem(at: macFileURL)
        }

        let ipadPayload = Data("Hello from OPad Simulator Documents via WebDAV \(UUID().uuidString)\n".utf8)
        try ipadPayload.write(to: ipadFileURL, options: .atomic)
        let ipadSha = sha256Hex(ipadPayload)
        try Data(ipadSha.utf8).write(to: labDir.appendingPathComponent("ipad-webdav-sha256.txt"), options: .atomic)

        wm.fileServer.config = FileServerConfig(enabled: true, port: port, token: token, bindAddress: "127.0.0.1")
        for _ in 0..<50 {
            if wm.fileServer.isReady { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(wm.fileServer.isReady, "FileServer failed to start: \(wm.fileServer.lastError ?? "unknown")")

        // Capture clean Public OPad proof screenshot of Share iPad Files (WebDAV) sheet
        await captureProof("webdav-sheet.png", view: AnyView(
            ZStack {
                Color(wm.theme.bg).ignoresSafeArea()
                WebDAVMountSheet(wm: wm)
            }
        ))

        // Signal host script to run HTTP Basic Auth checks + real /sbin/mount_webdav read/write + umount
        try Data("ready\n".utf8).write(to: labDir.appendingPathComponent("webdav-ready"), options: .atomic)

        let doneFlag = labDir.appendingPathComponent("webdav-done")
        var finished = false
        for _ in 0..<450 {
            if FileManager.default.fileExists(atPath: doneFlag.path) {
                finished = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(finished, "Timed out waiting for host WebDAV verifier")
        let hostStatus = (try? String(contentsOf: doneFlag, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        XCTAssertEqual(hostStatus, "0", "Host WebDAV / mount_webdav verifier failed: \(hostStatus)")

        // Verify the file written by macOS mount_webdav landed intact inside Simulator Documents!
        XCTAssertTrue(FileManager.default.fileExists(atPath: macFileURL.path), "macOS mount_webdav write did not appear in Simulator Documents")
        let macWritten = try Data(contentsOf: macFileURL)
        let expectedMacSha = try String(contentsOf: labDir.appendingPathComponent("mac-webdav-sha256.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(sha256Hex(macWritten), expectedMacSha, "SHA-256 mismatch on file written through macOS mount_webdav")

        try writeReceipt("receipt-webdav.json", payload: [
            "ok": true,
            "port": port,
            "ipadToMacFile": ipadFileName,
            "ipadToMacSha256": ipadSha,
            "macToIpadFile": macFileName,
            "macToIpadSha256": sha256Hex(macWritten),
            "macToIpadBytes": macWritten.count
        ], in: labDir)
    }

    // MARK: - 3. Universal File Explorer — Sandboxed SFTP (Download to iPad + Send to Device)

    func testSFTPBidirectionalDownloadAndSendWithSandboxedHost() async throws {
        let labDir = try requireLabDir()
        guard let portStr = env["OPAD_LAB_SFTP_PORT"], let port = Int(portStr),
              let user = env["OPAD_LAB_SFTP_USER"], !user.isEmpty,
              let keyPath = env["OPAD_LAB_SFTP_KEY_FILE"],
              let hostKeyPath = env["OPAD_LAB_SFTP_HOSTKEY_FILE"],
              let remoteDirPath = env["OPAD_LAB_REMOTE_DIR"] else {
            throw XCTSkip("SFTP lab env not provided")
        }

        let keyData = try Data(contentsOf: URL(fileURLWithPath: keyPath))
        let hostKey = try String(contentsOfFile: hostKeyPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let host = Host(name: "Lab-Workstation", hostname: "127.0.0.1", username: user, port: port, hostKey: hostKey)

        try Vault.save(keyData, "key/" + host.id)
        let docs = FileServerController.documents
        let downloadedURL = docs.appendingPathComponent("remote-greeting.txt")
        let localUploadName = "from-ipad-sftp.txt"
        let localUploadURL = docs.appendingPathComponent(localUploadName)
        defer {
            Vault.delete("key/" + host.id)
            try? FileManager.default.removeItem(at: downloadedURL)
            try? FileManager.default.removeItem(at: localUploadURL)
        }
        try? FileManager.default.removeItem(at: downloadedURL)

        let wm = WindowManager()
        wm.choose("builtin:kanagawa")
        wm.config.hosts = [host]
        let files = FilesController()
        files.attach(wm)

        // 1. Connect real SFTPFilesBackend and list remote directory
        let sftp = SFTPFilesBackend(host: host, wm: wm)
        defer { sftp.close() }
        let home = try await sftp.connect()
        let remoteItems = try await sftp.list(home, hidden: false)
        let greetingItem = try XCTUnwrap(remoteItems.first(where: { $0.name == "remote-greeting.txt" }),
                                         "Expected remote-greeting.txt in SFTP listing, got \(remoteItems.map(\.name))")

        // Navigate pane 0 to remote host and capture clean Folio Devices proof screenshot
        files.go(0, .folder(FileLocation(host: host.id, root: "/", path: home)))
        try await Task.sleep(for: .milliseconds(450))
        await captureProof("folio-devices.png", view: AnyView(
            FilesTile(wm: wm, tile: Tile(kind: .files), focused: true)
        ))

        // 2. Download to iPad (Remote -> iPad Documents) via real FilesController.downloadToIPad
        files.downloadToIPad(greetingItem, from: 0)
        var downloaded = false
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: downloadedURL.path) {
                downloaded = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(downloaded, "downloadToIPad did not save remote-greeting.txt; status=\(files.status)")
        let remoteOrig = try Data(contentsOf: URL(fileURLWithPath: remoteDirPath).appendingPathComponent("remote-greeting.txt"))
        let localCopy = try Data(contentsOf: downloadedURL)
        XCTAssertEqual(sha256Hex(localCopy), sha256Hex(remoteOrig), "SHA-256 mismatch after SFTP downloadToIPad")

        // 3. Send to Device (iPad Documents -> Remote) via real FilesController.sendToDevice
        let uploadPayload = Data("Hello from OPad Folio Send-to-Device over SFTP \(UUID().uuidString)\n".utf8)
        try uploadPayload.write(to: localUploadURL, options: .atomic)
        files.go(0, .folder(FileLocation(root: docs.path)))
        try await Task.sleep(for: .milliseconds(300))
        let localItem = FileItem(path: localUploadURL.path, name: localUploadName, isDirectory: false, size: Int64(uploadPayload.count))
        files.sendToDevice(localItem, from: 0, hostID: host.id)

        let remoteRoot = URL(fileURLWithPath: remoteDirPath, isDirectory: true)
        let expectedRemoteCandidates = [
            remoteRoot.appendingPathComponent("Downloads").appendingPathComponent(localUploadName),
            remoteRoot.appendingPathComponent("OPad").appendingPathComponent(localUploadName),
            remoteRoot.appendingPathComponent(localUploadName)
        ]
        var landedRemote: URL?
        for _ in 0..<100 {
            if let hit = expectedRemoteCandidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                landedRemote = hit
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let remoteUploadedURL = try XCTUnwrap(landedRemote, "sendToDevice did not upload \(localUploadName); status=\(files.status)")
        let remoteUploadedData = try Data(contentsOf: remoteUploadedURL)
        XCTAssertEqual(sha256Hex(remoteUploadedData), sha256Hex(uploadPayload), "SHA-256 mismatch after SFTP sendToDevice")

        try writeReceipt("receipt-sftp.json", payload: [
            "ok": true,
            "port": port,
            "remoteHome": home,
            "listedCount": remoteItems.count,
            "downloadFile": "remote-greeting.txt",
            "downloadSha256": sha256Hex(localCopy),
            "uploadFile": localUploadName,
            "uploadRemotePath": remoteUploadedURL.path,
            "uploadSha256": sha256Hex(remoteUploadedData)
        ], in: labDir)
    }
}
