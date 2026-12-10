import Citadel
import NIOCore
import NIOSSH
import Crypto
import Security
import XCTest
import UIKit
import WebKit
import Network

@testable import SSHProbe

// UIKit does not expose a hardware keyboard on a unit-test runner. These
// events enter the production pressesBegan responder at the HID boundary.
private final class ProbeKey: UIKey {
  var usage: UIKeyboardHIDUsage = .keyboardC
  var flags: UIKeyModifierFlags = []
  var text = ""
  override var keyCode: UIKeyboardHIDUsage { usage }
  override var modifierFlags: UIKeyModifierFlags { flags }
  override var characters: String { text }
  override var charactersIgnoringModifiers: String { text }
}

private final class ProbePress: UIPress {
  let input = ProbeKey()
  override var key: UIKey? { input }
}

@MainActor final class SSHTests: XCTestCase {
  private func file(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil))
    return try Data(contentsOf: url)
  }
  private func string(_ name: String) throws -> String {
    String(decoding: try file(name), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private func waitFor(_ message: String, session: TerminalSession, timeout: TimeInterval = 7, predicate: () -> Bool)
    async throws
  {
    let end = Date().addingTimeInterval(timeout)
    while !predicate() && Date() < end { try await Task.sleep(nanoseconds: 25_000_000) }
    guard predicate() else {
      XCTFail(message + "; status=" + session.status)
      throw CocoaError(.fileReadUnknown)
    }
  }
  private func sessionForTest(_ user: String, pinned: Bool) throws -> TerminalSession {
    let host = Host(
      name: "Fixture", hostname: "127.0.0.1", username: user, port: try Int(string("port")),
      hostKey: pinned ? try string("host.pub") : nil, attachCommand: "attach-fixture")
    if user == "fixture-pass" {
      try Vault.save(Data(try string("password").utf8), "password/" + host.id)
    } else {
      try Vault.save(try file("client"), "key/" + host.id)
    }
    let session = TerminalSession()
    session.host = host
    return session
  }
  private func awaitSetup(_ verifier: SetupHostVerifier, _ expected: (SetupHostVerifier.State)->Bool) async throws {
    let deadline = Date().addingTimeInterval(12)
    while !expected(verifier.state), Date() < deadline { try await Task.sleep(for:.milliseconds(25)) }
    guard expected(verifier.state) else {
      XCTFail("Unexpected onboarding probe state: " + String(describing:verifier.state))
      throw CocoaError(.fileReadUnknown)
    }
  }

  func testOnboardingPasswordRequiresTrustAndPreservesCredentialsOnFailure() async throws {
    let host = Host(name:"Fixture",hostname:"127.0.0.1",username:"fixture-pass",port:try Int(string("port")))
    let pass = try string("password")
    let pin = "trust/" + host.id
    let secret = "password/" + host.id
    let oldPin = Vault.read(pin), oldSecret = Vault.read(secret)
    defer {
      for (account, value) in [(pin,oldPin),(secret,oldSecret)] {
        if let value { try? Vault.save(value,account) } else { SecItemDelete(Vault.query(account) as CFDictionary) }
      }
    }
    SecItemDelete(Vault.query(pin) as CFDictionary)
    SecItemDelete(Vault.query(secret) as CFDictionary)
    let probe = SetupHostVerifier()
    defer { probe.cancel() }
    var successes = 0
    probe.test(host,credential:.password(pass)) { _ in successes += 1 }
    try await awaitSetup(probe) { if case .trust(let fp) = $0 { return fp.hasPrefix("SHA256:") }; return false }
    XCTAssertNil(Vault.read(secret))
    XCTAssertNil(Vault.read(pin))
    XCTAssertEqual(successes,0)
    probe.cancel()
    XCTAssertNil(Vault.read(pin))
    probe.test(host,credential:.password(pass)) { _ in successes += 1 }
    try await awaitSetup(probe) { if case .trust = $0 { return true }; return false }
    probe.trust()
    try await awaitSetup(probe) { if case .connected = $0 { return true }; return false }
    XCTAssertEqual(successes,1)
    XCTAssertEqual(Vault.read(secret),Data(pass.utf8))
    let trusted = try XCTUnwrap(Vault.read(pin))
    probe.test(host,credential:.password("incorrect-fixture-password")) { _ in XCTFail("Accepted incorrect password") }
    try await awaitSetup(probe) { if case .failed = $0 { return true }; return false }
    XCTAssertEqual(Vault.read(secret),Data(pass.utf8))
    let wrong = Data(try string("client.pub").utf8)
    XCTAssertNotEqual(wrong,trusted)
    try Vault.save(wrong,pin)
    probe.test(host,credential:.password(pass)) { _ in XCTFail("Accepted changed key") }
    try await awaitSetup(probe) { if case .failed(let message) = $0 { return message.contains("host key") }; return false }
    XCTAssertEqual(Vault.read(pin),wrong)
  }

  func testNetworkPreflightReachesLiveSSHAndReportsClosedPortAndCancellation() async throws {
    let port = try XCTUnwrap(Int(string("port")))
    try await SSHPreflight.connect(host: "127.0.0.1", port: port)
    let listener = try NWListener(using: .tcp)
    let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
    listener.stateUpdateHandler = { continuation.yield($0) }
    listener.newConnectionHandler = { $0.cancel() }
    listener.start(queue: .global())
    defer { listener.cancel(); continuation.finish() }
    var closedPort: UInt16?
    for await state in states {
      switch state {
      case .ready: closedPort = listener.port?.rawValue; listener.cancel()
      case .failed(let error): throw error
      default: break
      }
      if case .cancelled = state { break }
    }
    let target = try XCTUnwrap(closedPort)
    do {
      try await SSHPreflight.connect(host:"127.0.0.1",port:Int(target))
      XCTFail("Closed loopback port reported ready")
    } catch { XCTAssertEqual(error as? SSHConnectionFailure, .refused) }

    let task = Task { try await SSHPreflight.connect(host:"127.0.0.1",port:port) }
    task.cancel()
    do { try await task.value; XCTFail("Cancelled preflight succeeded") }
    catch { XCTAssertTrue(error is CancellationError) }
  }

  func testCredentialedSeedAutomaticallyAuthenticatesAgainstPinnedServer() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let host = Host(name:"Seed", hostname:"127.0.0.1", username:"fixture-pass",
                    port:try Int(string("port")), hostKey:try string("host.pub"))
    let account = "password/" + host.id
    let old = Vault.read(account)
    defer {
      if let old { try? Vault.save(old,account) } else { SecItemDelete(Vault.query(account) as CFDictionary) }
    }
    try Vault.save(Data(try string("password").utf8),account)
    func open(_ resume: Bool) -> SetupFlow {
      SetupFlow(replay:false,documents:FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                config:Config(hosts:[host]),currentTheme:nil,resume:resume,defaults:defaults)
    }
    do {
      let initial = open(false)
      initial.go(3)
      initial.next()
      XCTAssertEqual(initial.step,5)
      XCTAssertTrue(initial.waitsForSSH)
      initial.seedVerifier.cancel() // Simulate the first process losing its in-flight socket.
    }
    let flow = open(true)
    XCTAssertEqual(flow.seedCheckHost?.id,host.id)
    var finished = false
    flow.onFinish = { finished = true }
    flow.next()
    flow.go(6)
    flow.finish()
    XCTAssertFalse(finished)
    XCTAssertEqual(flow.step,5)
    let limit = Date().addingTimeInterval(12)
    while flow.seedCheckHost != nil && flow.step == 5 && Date() < limit {
      try await Task.sleep(for:.milliseconds(25))
    }
    XCTAssertNil(flow.seedCheckHost)
    XCTAssertEqual(flow.host?.id,host.id)
    XCTAssertEqual(flow.statuses[3],"auto")
    XCTAssertEqual(flow.flags["seedPending"],false)
    flow.next()
    XCTAssertEqual(flow.step,6)
  }

  func testSeededAuthenticationFailureRequiresRetryOrExplicitSkip() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let host = Host(name:"Fixture",hostname:"127.0.0.1",username:"invalid-" + suite,
                    port:try Int(string("port")),hostKey:try string("host.pub"))
    let account = "password/" + host.id
    try Vault.save(Data("invalid-fixture".utf8),account)
    defer { SecItemDelete(Vault.query(account) as CFDictionary) }
    let flow = SetupFlow(replay:false,documents:FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                         config:Config(hosts:[host]),currentTheme:nil,resume:false,defaults:defaults)
    flow.go(3)
    flow.next()
    try await awaitSetup(flow.seedVerifier) { if case .failed = $0 { return true }; return false }
    XCTAssertEqual(flow.step,4)
    flow.next()
    flow.go(7)
    XCTAssertEqual(flow.step,4)
    flow.skip()
    XCTAssertEqual(flow.statuses[3],"skipped")
    flow.next()
    XCTAssertEqual(flow.step,6)
  }

  func testOnboardingAuthenticatesGeneratedAndPassphraseProtectedEd25519Keys() async throws {
    let port = try XCTUnwrap(Int(string("port")))
    let pinned = try string("host.pub")
    let key = SetupCredential.generated()
    let publicKey = try XCTUnwrap(key.publicKey)
    let ssh = try await SSHClient.connect(host:"127.0.0.1",port:port,
        authenticationMethod:.passwordBased(username:"fixture-pass",password:try string("password")),
        hostKeyValidator:.trustedKeys([try NIOSSHPublicKey(openSSHPublicKey:pinned)]),reconnect:.never)
    do {
      try await ssh.withSFTP { client in
        try await client.withFile(filePath:"/generated.pub",flags:[.write,.create,.truncate]) { file in
          try await file.write(ByteBuffer(bytes:publicKey.utf8))
        }
      }
    } catch { try? await ssh.close(); throw error }
    try await ssh.close()
    let data = try file("client.encrypted")
    XCTAssertThrowsError(try SetupCredential.imported(data,passphrase:"wrong"))
    let imported = try SetupCredential.imported(data,passphrase:"fixture-passphrase")
    for (username, credential) in [("fixture-generated",key),("fixture-key",imported)] {
      let host = Host(name:"Fixture",hostname:"127.0.0.1",username:username,port:port,hostKey:pinned)
      let account = "key/" + host.id
      let old = Vault.read(account)
      defer {
        if let old { try? Vault.save(old,account) } else { SecItemDelete(Vault.query(account) as CFDictionary) }
      }
      let probe = SetupHostVerifier()
      defer { probe.cancel() }
      probe.test(host,credential:credential) { result in XCTAssertEqual(result.id,host.id) }
      try await awaitSetup(probe) { if case .connected = $0 { return true }; return false }
      let restored = try Curve25519.Signing.PrivateKey(rawRepresentation:XCTUnwrap(Vault.read(account)))
      XCTAssertEqual(SetupCredential.key(restored).publicKey,credential.publicKey)
    }
  }

  func testImagePasteThroughResponderTypesPathAndNoReturn() async throws {
    let session = try sessionForTest("fixture-pass", pinned: true)
    defer { session.stop() }
    session.connect()
    try await waitFor("Connected", session: session) { session.connected }
    session.send(source: session.view, data: Array("upload-wire\r".utf8)[...])
    try await waitFor("Raw receiver ready", session: session) { session.title == "upload-ready" }
    let surface = try XCTUnwrap(session.view as? ShellTerminalView)
    surface.shellFocused = true
    let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
      UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }
    let board = UIPasteboard.general
    let prior = board.items
    defer { board.items = prior }
    board.image = image
    surface.paste(nil)
    try await waitFor("Remote path and single trailing space", session: session) { session.title.hasPrefix("upload-received:/tmp/opad-") }
    let path = String(session.title.dropFirst("upload-received:".count))
    let ssh = try XCTUnwrap(session.sshClient)
    try await ssh.withSFTP { client in
      let result = try await client.withFile(filePath:path, flags:.read) { file in try await file.readAll() }
      XCTAssertEqual(Array(result.readableBytesView.prefix(8)), [137,80,78,71,13,10,26,10])
    }
    let host = try XCTUnwrap(session.host)
    let key = "terminal.uploads." + RemoteFiles.storageID(host.id)
    UserDefaults.standard.set([path: Date().addingTimeInterval(-8*86400), "/colors.toml": Date.distantPast], forKey:key)
    await RemoteFiles.cleanup(via:ssh,host:host.id)
    try await ssh.withSFTP { client in
      do { _ = try await client.getAttributes(at:path); XCTFail("Expired upload still present") } catch {}
      _ = try await client.getAttributes(at:"/colors.toml")
    }
  }

  func testAuthenticatedTerminalSurvivesDisplayMovesAndHotplug() async throws {
    let prepared = try sessionForTest("fixture-pass", pinned: true)
    let host = try XCTUnwrap(prepared.host)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let tablet = WindowManager(storage: directory)
    let monitor = WindowManager(storage: directory)
    tablet.config = Config(hosts: [host], workspaces: [])
    tablet.desk = Desktop(config: tablet.config)
    tablet.dismiss()
    let pair = DisplayCoordinator()
    pair.connect(tablet, external: false)
    pair.connect(monitor, external: true)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let prior = scene.keyWindow
    func mount(_ manager: WindowManager, size: CGSize) -> UIWindow {
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(origin: .zero, size: size)
      window.rootViewController = ShellController(manager)
      window.isHidden = false
      return window
    }
    let tabletWindow = mount(tablet, size: CGSize(width: 1180, height: 820))
    let monitorWindow = mount(monitor, size: CGSize(width: 720, height: 480))
    defer {
      monitorWindow.isHidden = true; tabletWindow.isHidden = true; prior?.makeKey()
      pair.disconnect(monitor); pair.disconnect(tablet)
      try? FileManager.default.removeItem(at: directory)
    }
    let id = try XCTUnwrap(tablet.open(.terminal, host.id))
    let session = pair.terminal(for: id)
    try await waitFor("Initial authenticated PTY", session: session) {
      session.title == "attach-fixture" && session.view.window === tabletWindow
    }
    let ssh = try XCTUnwrap(session.sshClient)
    let view = session.view
    view.feed(text: "history-before-transfer\r\n" + String(repeating: "line\r\n", count: 90))
    func hasHistory() -> Bool {
      String(decoding: view.getBufferAsData(), as: UTF8.self).contains("history-before-transfer")
    }
    try await waitFor("Marker entered native scrollback", session: session) { hasHistory() }
    // Leave a partial command on the remote PTY. Only the same remote shell
    // can complete it after the terminal crosses the display boundary.
    session.send(source: view, data: Array("input-".utf8)[...])
    tablet.run("display-move")
    try await waitFor("Same native framebuffer mounted on monitor", session: session) {
      monitor.remote.sessions[id] === session && view.window === monitorWindow && tablet.remote.sessions[id] == nil
    }
    XCTAssertTrue(hasHistory())
    XCTAssertIdentical(session.sshClient, ssh)
    session.send(source: view, data: Array("fixture\r".utf8)[...])
    try await waitFor("Remote PTY retained its line across move", session: session) { session.title == "input-fixture" }
    session.send(source: view, data: Array("again-".utf8)[...])
    pair.disconnect(monitor); monitorWindow.isHidden = true; monitorWindow.rootViewController = nil
    try await waitFor("Unplug reparented the framebuffer", session: session) {
      tablet.remote.sessions[id] === session && view.window === tabletWindow
    }
    XCTAssertTrue(hasHistory())
    XCTAssertIdentical(session.sshClient, ssh)
    session.send(source: view, data: Array("fixture\r".utf8)[...])
    try await waitFor("Remote PTY retained its line across unplug", session: session) { session.title == "again-fixture" }
    pair.connect(monitor, external: true)
    monitorWindow.rootViewController = ShellController(monitor); monitorWindow.isHidden = false
    try await waitFor("Replug restored the original window and PTY", session: session) {
      monitor.remote.sessions[id] === session && view.window === monitorWindow && session.sshClient === ssh
    }
    XCTAssertTrue(hasHistory())
    monitor.run("close")
    try await waitFor("Closing the tile released its SSH client", session: session) { session.sshClient == nil && !session.connected }
  }
  func testTunnelWebMovesAcrossDisplaysRetriesAndClosesOnce() async throws {
    let session = try sessionForTest("fixture-pass", pinned:true)
    defer { session.stop() }
    session.connect()
    try await waitFor("Authenticated tablet terminal", session:session) { session.connected }
    let host = try XCTUnwrap(session.host)
    let storage = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:storage) }
    let tablet = WindowManager(storage:storage)
    let monitor = WindowManager(storage:storage.appending(path:"other"))
    let unrelated = WindowManager(storage:storage.appending(path:"unrelated"))
    let pair = DisplayCoordinator()
    tablet.config = Config(hosts:[host],workspaces:[])
    tablet.desk = Desktop(config:tablet.config)
    pair.connect(tablet,external:false); pair.connect(monitor,external:true)
    defer { pair.disconnect(monitor); pair.disconnect(tablet) }
    let source = try XCTUnwrap(tablet.open(.terminal,host.id))
    tablet.remote.sessions[source] = session
    let raw = "localhost:" + (try string("web-port"))
    await tablet.remote.open(raw,from:source)
    let web = try XCTUnwrap(tablet.currentTile)
    let firstAddress = try XCTUnwrap(tablet.remote.address(for:web))
    XCTAssertTrue(pair.route("display-move", from:tablet, hardware:false))
    XCTAssertEqual(monitor.currentTile?.id,web.id)
    XCTAssertEqual(monitor.remote.address(for:web),firstAddress)
    XCTAssertNil(unrelated.remote.address(for:web))
    XCTAssertTrue(monitor.remote.label(for:web.id)?.contains(host.name) == true)
    monitor.remote.detach(source)
    XCTAssertNil(monitor.remote.address(for:web))
    await monitor.remote.retry(web)
    let newAddress = try XCTUnwrap(monitor.remote.address(for:web))
    let url = try XCTUnwrap(URL(string:newAddress))
    let (bytes,_) = try await URLSession.shared.data(from:url)
    XCTAssertEqual(String(decoding:bytes,as:UTF8.self),"forward")
    monitor.run("move-scratchpad")
    XCTAssertEqual(monitor.desk.scratchpad?.tile.id,web.id)
    XCTAssertNotNil(monitor.remote.address(for:web))
    monitor.run("close")
    try await Task.sleep(for:.milliseconds(150))
    do { _ = try await URLSession.shared.data(from:url); XCTFail("Monitor left source forward open") } catch {}
    XCTAssertNil(tablet.remote.address(for:web))
    XCTAssertNil(monitor.remote.address(for:web))

    // A listener opened on the monitor stays usable after its web tile returns to iPad.
    let monitorSource = try XCTUnwrap(monitor.open(.terminal, host.id))
    monitor.remote.sessions[monitorSource] = session
    await monitor.remote.open(raw, from: monitorSource)
    let restoredWeb = try XCTUnwrap(monitor.currentTile)
    let beforeUnplug = try XCTUnwrap(monitor.remote.address(for: restoredWeb))
    pair.disconnect(monitor)
    XCTAssertEqual(tablet.remote.address(for: restoredWeb), beforeUnplug)
    let (restoredBytes, _) = try await URLSession.shared.data(from: XCTUnwrap(URL(string: beforeUnplug)))
    XCTAssertEqual(String(decoding: restoredBytes, as: UTF8.self), "forward")
  }

  func testScratchpadSourceAndFloatingWebRetainRemoteSession() async throws {
    let session = try sessionForTest("fixture-pass", pinned:true)
    defer { session.stop() }
    session.connect()
    try await waitFor("Authenticated scratchpad source", session:session) { session.connected }
    let host = try XCTUnwrap(session.host)
    let storage = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:storage) }
    let manager = WindowManager(storage:storage)
    manager.config = Config(hosts:[host],workspaces:[[.terminal]])
    manager.desk = Desktop(config:manager.config)
    let source = try XCTUnwrap(manager.currentTile?.id)
    manager.remote.sessions[source] = session
    manager.run("move-scratchpad")
    XCTAssertEqual(manager.desk.scratchpad?.tile.id,source)
    manager.run("scratchpad")
    XCTAssertEqual(manager.remote.targets.map { $0.0 }, [source])
    let image = UIGraphicsImageRenderer(size: CGSize(width:1,height:1)).image { _ in }
    manager.remote.send(image)
    XCTAssertEqual(manager.currentTile?.id,source)
    XCTAssertEqual(manager.desk.scratchpad?.visible,true)
    let link = "localhost:" + (try string("web-port")) + "/"
    await manager.remote.open(link,from:source)
    let web = try XCTUnwrap(manager.currentTile)
    XCTAssertEqual(web.kind,.web)
    let address = try XCTUnwrap(manager.remote.address(for:web))
    manager.run("move-scratchpad")
    XCTAssertEqual(manager.desk.scratchpad?.tile.id,web.id)
    manager.run("scratchpad")
    let url = try XCTUnwrap(URL(string:address))
    let (bytes,_) = try await URLSession.shared.data(from:url)
    XCTAssertEqual(String(decoding:bytes,as:UTF8.self),"forward")
    manager.run("scratchpad"); manager.run("close")
    try await Task.sleep(for:.milliseconds(150))
    do { _ = try await URLSession.shared.data(from:url); XCTFail("Closed scratchpad leaked listener") } catch {}
  }
  func testWorkspaceMaintainsForwardLifetimeAndFollowsHostTheme() async throws {
    let session = try sessionForTest("fixture-pass", pinned:true)
    defer { session.stop() }
    session.connect()
    try await waitFor("Authenticated session", session:session) { session.connected }
    var host = try XCTUnwrap(session.host)
    host.syncTheme = true; host.followTheme = true
    host.colorsPath = "/colors.toml"; host.backgroundPath = "/background"
    let storage = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let manager = WindowManager(storage: storage)
    defer { try? FileManager.default.removeItem(at:storage) }
    manager.config = Config(hosts:[host],workspaces:[[.terminal]])
    manager.desk = Desktop(config:manager.config)
    manager.area = CGRect(x:0,y:0,width:2048,height:1536)
    let source = try XCTUnwrap(manager.desk.current.focus)
    manager.remote.sessions[source] = session
    manager.remote.reconcile(manager.desk)
    let link = "localhost:" + (try string("web-port")) + "/"
    await manager.remote.open(link,from:source)
    let first = try XCTUnwrap(manager.currentTile)
    let address = try XCTUnwrap(manager.remote.address(for:first))
    await manager.remote.open(link,from:source)
    let second = try XCTUnwrap(manager.currentTile)
    XCTAssertNotEqual(first.id, second.id)
    XCTAssertEqual(manager.remote.address(for:second),address)
    XCTAssertEqual(second.tunnelHost,host.id)
    manager.desk.current.close()
    let url = try XCTUnwrap(URL(string:address))
    let (bytes,_) = try await URLSession.shared.data(from:url)
    XCTAssertEqual(String(decoding:bytes,as:UTF8.self),"forward")
    manager.desk.current.focus = first.id; manager.desk.current.close()
    try await Task.sleep(for:.milliseconds(150))
    do { _ = try await URLSession.shared.data(from:url); XCTFail("Last Web tile left listener open") } catch {}
    manager.desk.current.focus = source
    await manager.remote.sync(source,host:host)
    let theme = manager.theme
    XCTAssertEqual(theme.id, "host:" + host.name)
    XCTAssertNotNil(theme.hostStorageID)
    defer { try? manager.remote.removeTheme(theme) }
    manager.open(.pencil)
    XCTAssertEqual(manager.theme.id,"builtin:tokyo-night")
    manager.desk.current.focus = source
    host.colorsPath = "/broken.toml"
    manager.config.hosts = [host]
    await manager.remote.sync(source,host:host)
    XCTAssertEqual(manager.theme, theme)
    XCTAssertTrue(manager.notice.contains("Host theme"))
  }

  func testLinkFormsAndPortBounds() {
    for raw in ["http://localhost:3000/a", "https://127.0.0.1:3000/", "http://[::1]:3000", "http://0.0.0.0:3000", "localhost:3000", "127.0.0.1:3000"] {
      XCTAssertEqual(TerminalDestination(raw)?.remotePort, 3000, raw)
    }
    XCTAssertNil(TerminalDestination("https://example.org:3000/a")?.remotePort)
    XCTAssertNil(TerminalDestination("file:///tmp/example"))
    XCTAssertNil(TerminalDestination("http://localhost:65536"))
    XCTAssertNil(TerminalDestination("http://localhost:0"))
  }
  func testPinnedRemoteFileModeAndThemeSync() async throws {
    let session = try sessionForTest("fixture-pass", pinned: true)
    defer { session.stop() }
    session.connect()
    try await waitFor("Connected", session: session) { session.connected }
    let ssh = try XCTUnwrap(session.sshClient)
    let data = Data("image fixture".utf8)
    let path = try await RemoteFiles.upload(data, via: ssh) { _ in }
    XCTAssertTrue(path.hasPrefix("/tmp/opad-"))
    try await ssh.withSFTP { client in
      let attrs = try await client.getAttributes(at: path)
      XCTAssertEqual((attrs.permissions ?? 0) & 0o777, 0o600)
      let saved = try await client.withFile(filePath: path, flags: .read) { file in try await file.readAll() }
      XCTAssertEqual(Data(saved.readableBytesView), data)
    }
    var host = try XCTUnwrap(session.host)
    host.colorsPath = "/colors.toml"; host.backgroundPath = "/background"
    let snapshot = try await RemoteFiles.theme(via: ssh, host: host, previous: [])
    XCTAssertEqual(snapshot.colors, try file("good.toml"))
    XCTAssertNotNil(snapshot.image)
    let unchanged = try await RemoteFiles.theme(via: ssh, host: host, previous: snapshot.stamps)
    XCTAssertNil(unchanged.colors); XCTAssertNil(unchanged.image)
    host.colorsPath = "/broken.toml"
    do { _ = try await RemoteFiles.theme(via: ssh, host: host, previous: []); XCTFail("malformed remote palette") } catch {}
  }
  func testExistingSSHDirectLoopbackAndClose() async throws {
    let session = try sessionForTest("fixture-pass", pinned: true)
    defer { session.stop() }
    session.connect()
    try await waitFor("Connected", session: session) { session.connected }
    let ssh = try XCTUnwrap(session.sshClient)
    let port = try XCTUnwrap(Int(string("web-port")))
    let forward = LoopbackForward(ssh: ssh, port: port)
    try await forward.start()
    defer { forward.close() }
    XCTAssertNotEqual(forward.localPort, port)
    let link = try XCTUnwrap(TerminalDestination("localhost:" + String(port) + "/dev?q=x"))
    let url = try XCTUnwrap(link.forwarded(to: forward.localPort))
    XCTAssertEqual(url.host, "127.0.0.1"); XCTAssertEqual(url.query, "q=x")
    var request = URLRequest(url: url); request.timeoutInterval = 3
    let (bytes, _) = try await URLSession.shared.data(for: request)
    XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "forward")
    let browser = WKWebView()
    browser.load(request)
    let deadline = Date().addingTimeInterval(8)
    var content = ""
    repeat {
      try await Task.sleep(for:.milliseconds(50))
      content = (try? await browser.evaluateJavaScript("document.body?.innerText")) as? String ?? ""
    } while !content.contains("forward") && Date() < deadline
    XCTAssertTrue(content.contains("forward"), "WebKit rendered HTTP through the authenticated forward")
    forward.close()
    try await Task.sleep(for: .milliseconds(100))
    do { _ = try await URLSession.shared.data(for: request); XCTFail("closed listener") } catch {}
  }
  func testPasswordTrustOnFirstUseAndReconnect() async throws {
    let s = try sessionForTest("fixture-pass", pinned: false)
    _ = SecItemDelete(Vault.query("trust/" + s.host!.id) as CFDictionary)
    defer { s.stop() }
    s.connect()
    try await waitFor("TOFU pending", session: s) { s.fingerprint?.hasPrefix("SHA256:") == true }
    s.trust(true)
    try await waitFor("Remote attach command readback", session: s) { s.title == "attach-fixture" }
    s.send(source: s.view, data: Array("input-fixture\r".utf8)[...])
    try await waitFor("Remote terminal input readback", session: s) { s.title == "input-fixture" }
    let transcript = s.view.getBufferAsData(kind: .active, encoding: .utf8)
    XCTAssertTrue(String(decoding: transcript, as: UTF8.self).contains("input-fixture"))
    s.send(source: s.view, data: Array("close-fixture\r".utf8)[...])
    try await waitFor("Disconnect status", session: s) {
      s.status.contains("reconnect") || s.status.contains("Reconnect")
    }
    s.send(source: s.view, data: [13])
    try await waitFor("Automatic accepted pin on reconnect", session: s) {
      s.title == "attach-fixture"
    }
    XCTAssertNil(s.fingerprint)
  }
  func testEd25519KeyAndPinnedHost() async throws {
    let s = try sessionForTest("fixture-key", pinned: true)
    defer { s.stop() }
    s.connect()
    try await waitFor("Pinned host and Ed25519 auth", session: s) { s.title == "attach-fixture" }
    XCTAssertNil(s.fingerprint)
    s.send(source: s.view, data: Array("again-fixture\r".utf8)[...])
    try await waitFor("Key-authenticated terminal input readback", session: s) {
      s.title == "again-fixture"
    }
  }
  func testRawGeneratedKeychainCredential() async throws {
    let s = try sessionForTest("fixture-key", pinned: true)
    defer { s.stop() }
    let key = try Curve25519.Signing.PrivateKey(sshEd25519: file("client"))
    try Vault.save(key.rawRepresentation, "key/" + s.host!.id)
    s.connect()
    try await waitFor("Raw generated-key format", session: s) { s.title == "attach-fixture" }
  }
  func testDeclineFirstUseSendsNoCommand() async throws {
    let s = try sessionForTest("fixture-pass", pinned: false)
    defer { s.stop() }
    _ = SecItemDelete(Vault.query("trust/" + s.host!.id) as CFDictionary)
    s.connect()
    try await waitFor("Host approval pending", session: s) { s.fingerprint != nil }
    s.trust(false)
    try await waitFor("Connection declined", session: s) { s.status.contains("declined") }
    XCTAssertEqual(s.title, "")
    XCTAssertNil(Vault.read("trust/" + s.host!.id))
  }
  func testRefusedPasswordReportsFailure() async throws {
    let s = try sessionForTest("fixture-pass", pinned: true)
    defer { s.stop() }
    try Vault.save(Data("invalid-fixture-password".utf8), "password/" + s.host!.id)
    s.connect()
    try await waitFor("Invalid credentials refused", session: s) { s.status.contains("Reconnect") }
    XCTAssertEqual(s.title, "")
    XCTAssertNil(s.fingerprint)
  }
  func testRejectedKeyFallsBackToSavedPassword() async throws {
    let s = try sessionForTest("fixture-pass", pinned: true)
    let account = "key/" + s.host!.id
    defer {
      s.stop()
      _ = SecItemDelete(Vault.query(account) as CFDictionary)
    }
    try Vault.save(try file("client"), account)
    s.connect()
    try await waitFor("Rejected key fell back to saved password", session: s) {
      s.title == "attach-fixture"
    }
  }
  func testRejectsChangedPin() async throws {
    let s = try sessionForTest("fixture-key", pinned: true)
    defer { s.stop() }
    s.host?.hostKey = try string("client.pub")
    s.connect()
    try await waitFor("Reject changed server key", session: s) { s.status.contains("Reconnect") }
    XCTAssertEqual(s.title, "")
    XCTAssertNil(s.fingerprint)
  }
  func testWakeBuffersInputAndKeepsLastFrame() async throws {
    let s = try sessionForTest("fixture-key", pinned: true)
    defer { s.stop() }
    s.connect()
    try await waitFor("Attached initially", session: s) { s.title == "attach-fixture" }
    NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    s.send(source: s.view, data: Array("close-fixture\r".utf8)[...])
    try await waitFor("Remote connection closed during sleep", session: s) { !s.connected }
    let frame = s.view.getBufferAsData(kind: .active, encoding: .utf8)
    NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    XCTAssertTrue(s.reconnecting)
    XCTAssertEqual(s.status, "")
    s.send(source: s.view, data: Array("again-".utf8)[...])
    s.send(source: s.view, data: Array("fixture\r".utf8)[...])
    XCTAssertEqual(s.view.getBufferAsData(kind: .active, encoding: .utf8), frame)
    try await waitFor("Buffered keystrokes reached the reopened PTY in order", session: s) { s.title == "again-fixture" }
    XCTAssertFalse(s.reconnecting)
  }

  func testSocketDropsJustAfterActivation() async throws {
    let s = try sessionForTest("fixture-key", pinned: true)
    defer { s.stop() }
    s.connect()
    try await waitFor("Initial connection", session: s) { s.title == "attach-fixture" }
    s.send(source: s.view, data: Array("late-drop-fixture\r".utf8)[...])
    try await waitFor("Remote drop scheduled", session: s) { s.title == "drop-armed" }
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: nil)
    XCTAssertTrue(s.connected)
    try await waitFor("Kernel reported dead socket after activation", session: s) { s.reconnecting }
    try await waitFor("Remote PTY restored", session: s) { s.title == "attach-fixture" }
    XCTAssertEqual(s.status, "")
  }

  func testWakeRetriesBeforeShowingReconnect() async throws {
    let s = try sessionForTest("fixture-pass", pinned: true)
    defer { s.stop() }
    s.connect()
    try await waitFor("Initial connection", session: s) { s.title == "attach-fixture" }
    NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    s.send(source: s.view, data: Array("close-fixture\r".utf8)[...])
    try await waitFor("Session suspended", session: s) { !s.connected }
    try Vault.save(Data("expired".utf8), "password/" + s.host!.id)
    let start = ContinuousClock.now
    NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    XCTAssertTrue(s.reconnecting)
    try await waitFor("Reconnect offered after three retries", session: s, timeout: 14) { !s.reconnecting }
    XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(7))
    XCTAssertTrue(s.status.localizedCaseInsensitiveContains("reconnect"))
  }

  func testClipboardWritesRespectSettingAndCapAndDenyQueries() async throws {
    let s = TerminalSession()
    let prefs = UserDefaults.standard
    prefs.removeObject(forKey: "terminal.allowClipboardWrite")
    defer { prefs.removeObject(forKey: "terminal.allowClipboardWrite"); s.stop() }
    UIPasteboard.general.string = "before"
    let payload = Data("edited locally".utf8).base64EncodedString()
    s.view.feed(text: "\u{1b}]52;c;" + payload + "\u{7}")
    try await waitFor("OSC 52 pasted decoded UTF-8 text", session: s) { UIPasteboard.general.string == "edited locally" }
    s.clipboardCopy(source: s.view, content: Data(repeating: 65, count: 1024 * 1024 + 1))
    XCTAssertEqual(UIPasteboard.general.string, "edited locally")
    prefs.set(false, forKey: "terminal.allowClipboardWrite")
    s.clipboardCopy(source: s.view, content: Data("forbidden".utf8))
    XCTAssertEqual(UIPasteboard.general.string, "edited locally")
    XCTAssertNil(s.clipboardRead(source: s.view))
  }

  func testRemotePTYReceivesOneSettledResize() async throws {
    let session = try sessionForTest("fixture-key", pinned: true)
    defer { session.stop() }
    session.sizeChanged(source: session.view, newCols: 80, newRows: 24)
    session.connect()
    try await waitFor("Initial shell", session: session) { session.title == "attach-fixture" }
    let start = ContinuousClock.now
    for width in 81...103 {
      session.sizeChanged(source: session.view, newCols: width, newRows: 39)
    }
    try await waitFor("Server received exactly one final size", session: session) {
      session.title == "resize:1:103x39"
    }
    XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(50))
    session.sizeChanged(source: session.view, newCols: 103, newRows: 39)
    session.sizeChanged(source: session.view, newCols: 0, newRows: 0)
    try await Task.sleep(for: .milliseconds(75))
    session.send(source: session.view, data: Array("size-report\r".utf8)[...])
    try await waitFor("No duplicate window change", session: session) {
      session.title == "report:1:103x39"
    }
  }

  func testTerminalChordsAndPreAccentDispatchReachRemotePTY() async throws {
    let session = try sessionForTest("fixture-key", pinned: true)
    defer { session.stop() }
    session.connect()
    try await waitFor("Initial shell", session: session) { session.title == "attach-fixture" }
    session.send(source: session.view, data: Array("raw-fixture\r".utf8)[...])
    try await waitFor("Remote raw mode", session: session) { session.title == "raw-ready" }

    let surface = try XCTUnwrap(session.view as? ShellTerminalView)
    surface.shellFocused = true
    var consumed: [UIKeyboardHIDUsage] = []
    surface.shellKey = { key in
      guard key.keyCode == .keyboardH, key.modifierFlags == .alternate else { return false }
      consumed.append(key.keyCode)
      return true
    }
    func press(_ usage: UIKeyboardHIDUsage, flags: UIKeyModifierFlags, text: String) {
      let event = ProbePress()
      event.input.usage = usage
      event.input.flags = flags
      event.input.text = text
      surface.pressesBegan([event], with: nil)
    }
    press(.keyboardH, flags: .alternate, text: "˙")
    press(.keyboardSpacebar, flags: .control, text: " ")
    press(.keyboardTab, flags: .shift, text: "\t")
    press(.keyboardC, flags: .control, text: "c")
    XCTAssertEqual(consumed, [.keyboardH])
    try await waitFor("Exact NUL, back-tab and ETX bytes", session: session) {
      session.title == "wire:001b5b5a03"
    }
  }

  func testSimulatorHardwareChordsReachRemotePTY() async throws {
    guard Bundle(for: Self.self).url(forResource: "hid-device", withExtension: nil) != nil else {
      throw XCTSkip("Add the AXe simulator CLI to PATH for host-driven keyboard input.")
    }
    let session = try sessionForTest("fixture-key", pinned: true)
    defer { session.stop() }
    let surface = try XCTUnwrap(session.view as? ShellTerminalView)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = try XCTUnwrap(scene.windows.first(where: \.isKeyWindow))
    let controller = UIViewController()
    controller.view = surface
    let previous = window.rootViewController
    window.rootViewController = controller
    defer { window.rootViewController = previous }
    var focusEvents = 0
    surface.shellKey = { key in
      guard key.keyCode == .keyboardH, key.modifierFlags.contains(.alternate) else { return false }
      focusEvents += 1
      return true
    }
    surface.shellFocused = true
    XCTAssertTrue(surface.becomeFirstResponder())
    window.layoutIfNeeded()
    session.connect()
    try await waitFor("Attached hardware terminal", session: session) { session.title == "attach-fixture" }
    session.send(source: surface, data: Array("raw-hid-fixture\r".utf8)[...])
    try await waitFor("Host HID produced exact PTY bytes", session: session, timeout: 15) {
      session.title == "wire:001b5b5a03"
    }
    XCTAssertEqual(focusEvents, 1)
  }

  func testBellPublishesOriginatingSession() async {
    let s = TerminalSession()
    defer { s.stop() }
    let fired = expectation(forNotification: Notification.Name("opad.terminalBell"), object: s)
    s.view.feed(text: "\u{7}")
    await fulfillment(of: [fired], timeout: 3)
  }
}
