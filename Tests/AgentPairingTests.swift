import XCTest
@testable import CoreTests

final class AgentPairingTests: XCTestCase {
    private struct SeededRNG: RandomNumberGenerator {
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    func testGenerateCodeIsSixDigitsInRange() {
        var rng = SeededRNG()
        for _ in 0..<50 {
            let code = AgentPairing.generateCode(using: &rng)
            XCTAssertEqual(code.count, 6)
            let value = Int(code)
            XCTAssertNotNil(value)
            XCTAssertTrue((100_000...999_999).contains(value ?? 0))
        }
    }

    func testFormattersMatchSpec() {
        let curl = AgentPairing.curlCommand(ip: "192.168.1.50", port: 8492, code: "482913")
        XCTAssertEqual(
            curl,
            "curl -fsSL https://raw.githubusercontent.com/0xkaitou/opad/main/scripts/pair.sh | bash -s -- 192.168.1.50:8492 482913"
        )
        let prompt = AgentPairing.agentPrompt(ip: "192.168.1.50", port: 8492, code: "482913")
        XCTAssertEqual(
            prompt,
            "Pair my computer with OPad at 192.168.1.50:8492 using code 482913 (run scripts/pair.sh from https://github.com/0xkaitou/opad)"
        )
    }

    func testSmartAddressPickerPrefersTailscaleWhenAvailable() {
        let req = AgentPairing.Request(
            code: "123456",
            name: "workstation",
            hostname: "workstation.local",
            lanIp: "192.168.1.25",
            tailscaleIp: "100.64.0.42",
            username: "alice",
            port: 22
        )

        // 1. Peer arrived over 100.x (even IPv4-mapped IPv6) -> prefer tailscaleIp.
        let viaPeer = AgentPairing.validateAndResolve(
            request: req,
            expectedCode: "123456",
            peerIP: "::ffff:100.90.1.2",
            ipadAddresses: .init(lanIP: "192.168.1.10", tailscaleIP: nil)
        )
        XCTAssertEqual(viaPeer, .success(.init(name: "workstation", hostname: "100.64.0.42", username: "alice", port: 22, viaTailscale: true)))

        // 2. iPad has a 100.x Tailscale interface -> prefer tailscaleIp even if request came over LAN.
        let viaIpadTS = AgentPairing.validateAndResolve(
            request: req,
            expectedCode: "123456",
            peerIP: "192.168.1.25",
            ipadAddresses: .init(lanIP: "192.168.1.10", tailscaleIP: "100.88.2.3")
        )
        XCTAssertEqual(viaIpadTS, .success(.init(name: "workstation", hostname: "100.64.0.42", username: "alice", port: 22, viaTailscale: true)))

        // 3. No Tailscale on peer or iPad -> use LAN IP.
        let viaLAN = AgentPairing.validateAndResolve(
            request: req,
            expectedCode: "123456",
            peerIP: "192.168.1.25",
            ipadAddresses: .init(lanIP: "192.168.1.10", tailscaleIP: nil)
        )
        XCTAssertEqual(viaLAN, .success(.init(name: "workstation", hostname: "192.168.1.25", username: "alice", port: 22, viaTailscale: false)))

        // 4. Neither Tailscale nor LAN IP -> fall back to hostname.
        let hostOnly = AgentPairing.Request(
            code: "123456", name: "workstation", hostname: "workstation.local",
            lanIp: nil, tailscaleIp: nil, username: "alice", port: 2222
        )
        let viaHost = AgentPairing.validateAndResolve(
            request: hostOnly,
            expectedCode: "123456",
            peerIP: "192.168.1.25",
            ipadAddresses: .init(lanIP: "192.168.1.10", tailscaleIP: nil)
        )
        XCTAssertEqual(viaHost, .success(.init(name: "workstation", hostname: "workstation.local", username: "alice", port: 2222, viaTailscale: false)))
    }

    func testValidationRejectsWrongCodeBadUsernameBadPortAndControlChars() {
        let base = AgentPairing.Request(
            code: "123456", name: "box", hostname: "192.168.1.20",
            lanIp: "192.168.1.20", tailscaleIp: nil, username: "alice", port: 22
        )
        let ipad = AgentPairing.LocalAddresses(lanIP: "192.168.1.10", tailscaleIP: nil)

        var wrongCode = base; wrongCode.code = "999999"
        XCTAssertEqual(AgentPairing.validateAndResolve(request: wrongCode, expectedCode: "123456", peerIP: nil, ipadAddresses: ipad), .failure(.invalidCode))

        var badUser = base; badUser.username = "alice; rm -rf /"
        XCTAssertEqual(AgentPairing.validateAndResolve(request: badUser, expectedCode: "123456", peerIP: nil, ipadAddresses: ipad), .failure(.invalidUsername))

        var newlineUser = base; newlineUser.username = "alice\nbob"
        XCTAssertEqual(AgentPairing.validateAndResolve(request: newlineUser, expectedCode: "123456", peerIP: nil, ipadAddresses: ipad), .failure(.invalidUsername))

        var badHost = base; badHost.hostname = "bad host\n"; badHost.lanIp = "bad host"
        XCTAssertEqual(AgentPairing.validateAndResolve(request: badHost, expectedCode: "123456", peerIP: nil, ipadAddresses: ipad), .failure(.invalidHostname))

        var zeroPort = base; zeroPort.port = 0
        XCTAssertEqual(AgentPairing.validateAndResolve(request: zeroPort, expectedCode: "123456", peerIP: nil, ipadAddresses: ipad), .failure(.invalidPort))

        var highPort = base; highPort.port = 70000
        XCTAssertEqual(AgentPairing.validateAndResolve(request: highPort, expectedCode: "123456", peerIP: nil, ipadAddresses: ipad), .failure(.invalidPort))
    }

    func testHTTPRouterPubkeyAndPairEndpoints() throws {
        let session = AgentPairing.Session(
            code: "654321",
            listenPort: 8492,
            localAddresses: .init(lanIP: "192.168.1.10", tailscaleIP: nil)
        )
        let pub = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey opad"

        // GET /pubkey with valid code -> 200 text/plain
        let okKey = AgentPairing.handleHTTP(
            HTTPRequest(method: "GET", target: "/pubkey?code=654321", headers: [:], body: Data()),
            session: session,
            publicKey: pub
        )
        XCTAssertEqual(okKey.status, 200)
        XCTAssertEqual(String(data: okKey.body, encoding: .utf8), pub + "\n")

        // GET /pubkey with wrong code -> 403
        let badKey = AgentPairing.handleHTTP(
            HTTPRequest(method: "GET", target: "/pubkey?code=000000", headers: [:], body: Data()),
            session: session,
            publicKey: pub
        )
        XCTAssertEqual(badKey.status, 403)

        // POST /pair with wrong code -> 403
        let badBody = try JSONEncoder().encode(AgentPairing.Request(
            code: "000000", name: "box", hostname: "192.168.1.20",
            lanIp: "192.168.1.20", tailscaleIp: nil, username: "alice", port: 22
        ))
        let badPair = AgentPairing.handleHTTP(
            HTTPRequest(method: "POST", target: "/pair", headers: [:], body: badBody, peer: "192.168.1.20"),
            session: session,
            publicKey: pub
        )
        XCTAssertEqual(badPair.status, 403)

        // POST /pair with valid code -> 200 + callback invoked
        var delivered: AgentPairing.ResolvedHost?
        let okBody = try JSONEncoder().encode(AgentPairing.Request(
            code: "654321", name: "box", hostname: "box.local",
            lanIp: "192.168.1.20", tailscaleIp: nil, username: "alice", port: 22
        ))
        let okPair = AgentPairing.handleHTTP(
            HTTPRequest(method: "POST", target: "/pair", headers: [:], body: okBody, peer: "192.168.1.20"),
            session: session,
            publicKey: pub,
            onResolved: { delivered = $0 }
        )
        XCTAssertEqual(okPair.status, 200)
        XCTAssertEqual(delivered, .init(name: "box", hostname: "192.168.1.20", username: "alice", port: 22, viaTailscale: false))
    }
}
