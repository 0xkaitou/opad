import XCTest

final class TailscalePolicyTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testHostnameSanitization() {
        XCTAssertEqual(TailscaleConfig.sanitizedHostname(nil), "opad")
        XCTAssertEqual(TailscaleConfig.sanitizedHostname("   "), "opad")
        XCTAssertEqual(TailscaleConfig.sanitizedHostname("My iPad_Pro 11!"), "my-ipad-pro-11")
        XCTAssertEqual(TailscaleConfig.sanitizedHostname("---Edge---"), "edge")
        let long = String(repeating: "a", count: 90)
        XCTAssertEqual(TailscaleConfig.sanitizedHostname(long).count, 63)
    }

    func testHeadscaleControlURLValidation() throws {
        XCTAssertNil(try TailscaleConfig.validatedControlURL(nil))
        XCTAssertNil(try TailscaleConfig.validatedControlURL("   "))

        let headscale = try TailscaleConfig.validatedControlURL("https://headscale.example.org:8443")
        XCTAssertEqual(headscale?.absoluteString, "https://headscale.example.org:8443")

        // Loopback HTTP allowed for local development testing.
        let local = try TailscaleConfig.validatedControlURL("http://127.0.0.1:8080")
        XCTAssertEqual(local?.host, "127.0.0.1")
        let localhost = try TailscaleConfig.validatedControlURL("http://localhost:8080")
        XCTAssertEqual(localhost?.host, "localhost")

        // Remote plain HTTP rejected.
        XCTAssertThrowsError(try TailscaleConfig.validatedControlURL("http://headscale.example.org")) { error in
            XCTAssertEqual(error as? TailscaleConfig.ValidationError, .insecureControlURL)
        }

        // Non-HTTP schemes and embedded credentials rejected.
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "https://user:pass@headscale.example.org", "not a url", "https://"] {
            XCTAssertThrowsError(try TailscaleConfig.validatedControlURL(bad), "Expected failure for \(bad)")
        }
    }

    func testStateDirAndAuthKeyFileTraversalGuards() throws {
        XCTAssertEqual(try TailscaleConfig.validatedStateDirName(nil), "tailscale-state")
        XCTAssertEqual(try TailscaleConfig.validatedStateDirName("mesh/node1"), "mesh/node1")
        for badDir in ["/tmp/ts", "../escape", "a/../b", "~/ts", "a\\b"] {
            XCTAssertThrowsError(try TailscaleConfig.validatedStateDirName(badDir)) { error in
                XCTAssertEqual(error as? TailscaleConfig.ValidationError, .invalidStateDir)
            }
        }

        XCTAssertEqual(try TailscaleConfig.validatedAuthKeyFilename(nil), "tailscale-authkey.import")
        XCTAssertEqual(try TailscaleConfig.validatedAuthKeyFilename("custom.key"), "custom.key")
        for badFile in ["../key", "sub/key", ".", "..", "a\\b"] {
            XCTAssertThrowsError(try TailscaleConfig.validatedAuthKeyFilename(badFile)) { error in
                XCTAssertEqual(error as? TailscaleConfig.ValidationError, .invalidAuthKeyFile)
            }
        }
    }

    func testAuthKeyExtractionAcceptsTailscaleAndHeadscaleKeys() {
        let tsKey = "  # comment line\n\n  tskey-auth-kExample1234567890-abcdef  \n"
        XCTAssertEqual(TailscaleConfig.extractAuthKey(from: tsKey), "tskey-auth-kExample1234567890-abcdef")

        let headscaleKey = "0123456789abcdef0123456789abcdef0123456789abcdef\n"
        XCTAssertEqual(TailscaleConfig.extractAuthKey(from: headscaleKey), "0123456789abcdef0123456789abcdef0123456789abcdef")

        XCTAssertNil(TailscaleConfig.extractAuthKey(from: ""))
        XCTAssertNil(TailscaleConfig.extractAuthKey(from: "short"))
        XCTAssertNil(TailscaleConfig.extractAuthKey(from: "key with spaces"))
        XCTAssertNil(TailscaleConfig.extractAuthKey(from: "first-key-12345\nsecond-key-67890"))
    }

    func testConfigLoadDecodesTailscaleAndRejectsInvalidControlURL() throws {
        let dir = try temporaryDirectory()
        let validJSON = """
        {
          "tailscale": {
            "enabled": true,
            "hostname": "ipad-dev",
            "controlURL": "https://headscale.example.org",
            "ephemeral": true,
            "hosts": ["*.ts.net", "buildbox"]
          },
          "hosts": [
            {
              "name": "workstation",
              "hostname": "workstation.example.ts.net",
              "username": "dev",
              "viaTailscale": true
            }
          ]
        }
        """
        try Data(validJSON.utf8).write(to: dir.appendingPathComponent("omarchy-pad.json"))
        let loaded = try Config.load(at: dir)
        XCTAssertEqual(loaded.effectiveTailscale?.effectiveEnabled, true)
        XCTAssertEqual(loaded.effectiveTailscale?.effectiveHostname, "ipad-dev")
        XCTAssertEqual(loaded.effectiveTailscale?.controlURL, "https://headscale.example.org")
        XCTAssertEqual(loaded.effectiveTailscale?.effectiveEphemeral, true)
        XCTAssertEqual(loaded.hosts?.first?.usesTailscale, true)

        // Also accepts `tailnet` alias key per spec Section 17.
        let aliasJSON = """
        {
          "tailnet": {
            "enabled": true,
            "authKeyFile": "ts.import"
          },
          "hosts": [
            { "name": "box", "hostname": "box.example.ts.net", "username": "dev", "tailnet": true }
          ]
        }
        """
        try Data(aliasJSON.utf8).write(to: dir.appendingPathComponent("omarchy-pad.json"))
        let loadedAlias = try Config.load(at: dir)
        XCTAssertEqual(loadedAlias.effectiveTailscale?.effectiveAuthKeyFilename, "ts.import")
        XCTAssertEqual(loadedAlias.hosts?.first?.usesTailscale, true)

        // Invalid remote HTTP controlURL fails Config.load.
        let invalidJSON = """
        {
          "tailscale": {
            "enabled": true,
            "controlURL": "http://insecure.example.org"
          }
        }
        """
        try Data(invalidJSON.utf8).write(to: dir.appendingPathComponent("omarchy-pad.json"))
        XCTAssertThrowsError(try Config.load(at: dir))
    }

    func testPerHostRoutingPolicy() {
        let lanHost = Host(name: "lan", hostname: "192.168.1.50", username: "dev")
        let magicHost = Host(name: "devbox", hostname: "devbox.example.ts.net", username: "dev", port: 2222)
        let explicitHost = Host(name: "explicit", hostname: "10.0.0.8", username: "dev", viaTailscale: true)
        let optOutMagicHost = Host(name: "optout", hostname: "optout.example.ts.net", username: "dev", viaTailscale: false)
        let patternHost = Host(name: "staging", hostname: "app.corp.internal", username: "dev")

        let disabledConfig = TailscaleConfig(enabled: false)
        let enabledConfig = TailscaleConfig(enabled: true, hosts: ["*.corp.internal", "lan"])

        // When disabled, non-explicit hosts (even .ts.net) route directly.
        XCTAssertEqual(TailscaleBridgePolicy.decide(host: lanHost, config: disabledConfig, compiledIn: false), .direct)
        XCTAssertEqual(TailscaleBridgePolicy.decide(host: magicHost, config: disabledConfig, compiledIn: false), .direct)

        // When embedded tsnet is NOT compiled in (public builds), ALWAYS route directly via OS sockets so the
        // system Tailscale VPN app handles 100.x / .ts.net hosts seamlessly — never block with a build error!
        let ts100Host = Host(name: "gpu-box", hostname: "100.64.0.42", username: "dev", viaTailscale: true)
        XCTAssertEqual(TailscaleBridgePolicy.decide(host: explicitHost, config: disabledConfig, compiledIn: false), .direct)
        XCTAssertEqual(TailscaleBridgePolicy.decide(host: ts100Host, config: enabledConfig, compiledIn: false), .direct)
        XCTAssertEqual(TailscaleBridgePolicy.decide(host: magicHost, config: enabledConfig, compiledIn: false), .direct)
        XCTAssertFalse(TailscaleBuildSupport.unavailableMessage.contains("build-tsnet-xcframework.sh"))

        // Explicit viaTailscale: true routes via embedded Tailscale only when compiled in.
        XCTAssertEqual(
            TailscaleBridgePolicy.decide(host: explicitHost, config: disabledConfig, compiledIn: true),
            .viaTailscale(targetHost: "10.0.0.8", targetPort: 22)
        )

        // When enabled, .ts.net and tailscale.hosts patterns match.
        XCTAssertEqual(
            TailscaleBridgePolicy.decide(host: magicHost, config: enabledConfig, compiledIn: true),
            .viaTailscale(targetHost: "devbox.example.ts.net", targetPort: 2222)
        )
        XCTAssertEqual(
            TailscaleBridgePolicy.decide(host: patternHost, config: enabledConfig, compiledIn: true),
            .viaTailscale(targetHost: "app.corp.internal", targetPort: 22)
        )
        XCTAssertEqual(
            TailscaleBridgePolicy.decide(host: lanHost, config: enabledConfig, compiledIn: true),
            .viaTailscale(targetHost: "192.168.1.50", targetPort: 22)
        )

        // Explicit opt-out always stays direct.
        XCTAssertEqual(
            TailscaleBridgePolicy.decide(host: optOutMagicHost, config: enabledConfig, compiledIn: true),
            .direct
        )
    }

    func testLoginURLValidationAndStatusJSONParsing() throws {
        let headscale = URL(string: "https://headscale.example.org")!
        XCTAssertTrue(TailscaleBridgePolicy.isTailscaleLoginURL(URL(string: "https://login.tailscale.com/a/abc123")!))
        XCTAssertTrue(TailscaleBridgePolicy.isTailscaleLoginURL(URL(string: "https://headscale.example.org/register/nodekey")!, controlURL: headscale))
        XCTAssertFalse(TailscaleBridgePolicy.isTailscaleLoginURL(URL(string: "https://evil.example.net/login")!, controlURL: headscale))
        XCTAssertFalse(TailscaleBridgePolicy.isTailscaleLoginURL(URL(string: "tailscale://login")!))

        let needsLoginJSON = """
        {
          "BackendState": "NeedsLogin",
          "AuthURL": "https://login.tailscale.com/a/0123456789abcdef",
          "TailscaleIPs": []
        }
        """
        let loginSnap = try XCTUnwrap(TailscaleBridgePolicy.parseStatusJSON(Data(needsLoginJSON.utf8)))
        XCTAssertEqual(loginSnap.meshState(), .needsLogin(URL(string: "https://login.tailscale.com/a/0123456789abcdef")!))

        let runningJSON = """
        {
          "BackendState": "Running",
          "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::1"],
          "CurrentTailnet": { "Name": "example.ts.net" }
        }
        """
        let runSnap = try XCTUnwrap(TailscaleBridgePolicy.parseStatusJSON(Data(runningJSON.utf8)))
        XCTAssertEqual(runSnap.meshState(), .connected(addresses: ["100.64.0.10", "fd7a:115c:a1e0::1"], tailnetName: "example.ts.net"))
        XCTAssertEqual(runSnap.meshState().pillTone, .ok)

        let extracted = TailscaleBridgePolicy.parseAuthURL(fromLogLine: "To authenticate, visit: https://login.tailscale.com/a/deadbeef.")
        XCTAssertEqual(extracted?.absoluteString, "https://login.tailscale.com/a/deadbeef")
    }

    func testBackgroundIdleStopPolicy() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(TailscaleBridgePolicy.shouldStopForBackgroundIdle(activeForwardCount: 1, backgroundedAt: t0, now: t0.addingTimeInterval(120)))
        XCTAssertFalse(TailscaleBridgePolicy.shouldStopForBackgroundIdle(activeForwardCount: 0, backgroundedAt: t0, now: t0.addingTimeInterval(59)))
        XCTAssertTrue(TailscaleBridgePolicy.shouldStopForBackgroundIdle(activeForwardCount: 0, backgroundedAt: t0, now: t0.addingTimeInterval(60)))
        XCTAssertFalse(TailscaleBridgePolicy.shouldStopForBackgroundIdle(activeForwardCount: 0, backgroundedAt: nil, now: t0.addingTimeInterval(120)))
    }
}
