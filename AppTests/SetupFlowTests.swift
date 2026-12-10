import XCTest
import Security
import NIOCore
import Network
@testable import OPad

@MainActor final class SetupFlowTests: XCTestCase {
    func testPowerButtonEdgeForEveryInterfaceOrientation() {
        XCTAssertEqual(PowerButtonEdge(orientation: .portrait), .topRight)
        XCTAssertEqual(PowerButtonEdge(orientation: .portraitUpsideDown), .bottomLeft)
        XCTAssertEqual(PowerButtonEdge(orientation: .landscapeRight), .upperLeft)
        XCTAssertEqual(PowerButtonEdge(orientation: .landscapeLeft), .lowerRight)
    }

    func testForwardAcceptsSeededHostAndBackAllowsReview() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = Host(name: "First", hostname: "127.0.0.1", username: suite, port: 9)
        let account = "password/" + first.id
        try Vault.save(Data("test".utf8), account)
        defer { SecItemDelete(Vault.query(account) as CFDictionary) }
        let second = Host(name: "Second", hostname: "second.example.org", username: "guest")
        let config = Config(hosts: [first, second])
        func open(_ resume: Bool) -> SetupFlow {
            SetupFlow(replay: false, documents: FileManager.default.temporaryDirectory, config: config, currentTheme: nil,
                      resume: resume, defaults: defaults)
        }
        let flow = open(false)
        flow.go(3)
        flow.next()
        XCTAssertEqual(flow.step, 5)
        XCTAssertEqual(flow.statuses[3], "checking")
        XCTAssertEqual(flow.host?.id, first.id)
        XCTAssertEqual(flow.flags["autoHost"], true)
        flow.back()
        XCTAssertEqual(flow.step, 4)
        flow.host = second
        let resumed = open(true)
        XCTAssertEqual(resumed.step, 4)
        XCTAssertEqual(resumed.host?.id, second.id)
        resumed.next()
        XCTAssertEqual(resumed.step, 4)
        resumed.skip()
        XCTAssertEqual(resumed.step, 5)
    }

    func testManualSSHDraftRequiresVerificationOrExplicitSkip() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func open(_ resume: Bool) -> SetupFlow {
            SetupFlow(replay: false, documents: FileManager.default.temporaryDirectory, config: Config(),
                      currentTheme: nil, resume: resume, defaults: defaults)
        }
        let host = Host(name: "Example", hostname: "server.local", username: "test")
        let flow = open(false)
        flow.go(4)
        flow.beginManualHost(host)
        let resumed = open(true)
        resumed.next()
        resumed.go(7)
        XCTAssertEqual(resumed.step, 4)
        XCTAssertEqual(resumed.host?.id, host.id)
        resumed.verifiedManualHost(host)
        resumed.next()
        resumed.next()
        XCTAssertEqual(resumed.step, 6)
    }

    func testTransportRecoveryDistinguishesLANFromPublicAndAuthenticationFailures() {
        for host in ["server.local", "10.1.2.3", "192.168.0.1", "172.31.0.2", "fd00::5", "fe80::2"] {
            XCTAssertTrue(SSHConnectionFailure.message(ChannelError.connectTimeout(.seconds(1)), host: host)?.contains("If Local Network access is off") == true, host)
        }
        for host in ["127.0.0.1", "localhost", "example.org", "172.32.0.1", "2001:db8::5"] {
            XCTAssertFalse(SSHConnectionFailure.message(ChannelError.connectTimeout(.seconds(1)), host: host)?.contains("Privacy") == true, host)
        }
        XCTAssertTrue(SSHConnectionFailure.message(ChannelError.connectTimeout(.seconds(1)), host: "printer.local", guidedAccess: true)?.contains("triple-click") == true)
        XCTAssertEqual(SSHConnectionFailure.reason(NWError.posix(.ENETDOWN), localNetworkDenied: true), .localNetworkDenied)
        XCTAssertEqual(SSHConnectionFailure.reason(NWError.posix(.EPERM)), .permission)
        XCTAssertEqual(SSHConnectionFailure.reason(NWError.posix(.EACCES)), .permission)
        XCTAssertEqual(SSHConnectionFailure.reason(NWError.posix(.ECONNREFUSED)), .refused)
        XCTAssertNil(SSHConnectionFailure.message(CocoaError(.fileReadUnknown), host: "server.local"))
    }

    func testHostSourcesMergeInPriorityOrderAndRequireRealCredentials() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let ref = "key/" + suite
        defer { SecItemDelete(Vault.query(ref) as CFDictionary) }
        let managed = [["alias": "Managed", "host": "127.0.0.1", "user": "first", "keyRef": ref]]
        defaults.set(["opad.hosts": managed], forKey: "com.apple.configuration.managed")
        let file = [["alias": "Duplicate", "host": "127.0.0.1", "user": "first"],
                    ["alias": "Files", "host": "127.0.0.1", "user": "second", "password": "ignored"]]
        try JSONSerialization.data(withJSONObject: file).write(to: dir.appendingPathComponent("hosts.json"))
        let saved = Host(name: "Imported", hostname: "127.0.0.1", username: suite)
        func open() -> SetupFlow {
            SetupFlow(replay: false, documents: dir, config: Config(hosts: [saved]),
                      currentTheme: nil, resume: false, defaults: defaults)
        }
        let missing = open()
        XCTAssertEqual(missing.configuredHosts.map(\.name), ["Managed", "Files", "Imported"])
        XCTAssertFalse(missing.canAutoHost)
        missing.go(3); missing.next()
        XCTAssertEqual(missing.step, 4)
        try Data(repeating: 7, count: 32).write(to: dir.appendingPathComponent("ssh-key.import"))
        let staged = open()
        XCTAssertTrue(staged.canAutoHost)
        XCTAssertEqual(staged.host?.id, saved.id)
        try Vault.save(Data(repeating: 3, count: 32), ref)
        let referenced = open()
        XCTAssertEqual(referenced.host?.name, "Managed")
        XCTAssertTrue(referenced.canAutoHost)
    }

    func testResumePreservesChoicesAndSkippedHost() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = Host(name: "Example", hostname: "example.org", username: "guest")
        let config = Config(hosts: [host])
        func open(resuming: Bool) -> SetupFlow {
            SetupFlow(replay: false, documents: FileManager.default.temporaryDirectory,
                      config: config, currentTheme: nil, resume: resuming, defaults: defaults)
        }
        let flow = open(resuming: false)
        flow.themeID = "builtin:nord"
        flow.setStatus("ok")
        flow.go(4)
        flow.skip()

        let resumed = open(resuming: true)
        XCTAssertEqual(resumed.step, 5)
        XCTAssertEqual(resumed.themeID, "builtin:nord")
        XCTAssertEqual(resumed.statuses[0], "ok")
        XCTAssertEqual(resumed.statuses[3], "skipped")
        XCTAssertNil(resumed.host)
        XCTAssertNil(defaults.object(forKey: "onboarding.version"))

        resumed.recordCompletion()
        XCTAssertEqual(defaults.integer(forKey: "onboarding.version"), SetupFlow.version)
        XCTAssertNil(defaults.object(forKey: "onboarding.step"))
        XCTAssertEqual(defaults.stringArray(forKey: "onboarding.statuses")?.last, "ok")
    }
}
