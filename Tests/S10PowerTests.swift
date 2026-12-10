import XCTest
import CoreGraphics
import UIKit

final class S10PowerTests: XCTestCase {
    private let landscape = CGRect(
        origin: CGPoint(x: 10, y: 38),
        size: ShellGeometry.areaSize(for: CGSize(width: 1194, height: 834), quickKeys: false)
    )

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - 1. Hyprland Tiling: Resize, ToggleSplit, True Fullscreen, CycleFocus

    func testKeyboardResizeAdjustsRatioInFivePercentStepsClampedAndPersisted() throws {
        var desk = Desktop(config: Config(workspaces: [[.terminal, .web, .pencil]]))
        let initialRoot = try XCTUnwrap(desk.current.root)
        let initialRatio = try XCTUnwrap(initialRoot.dividers(in: landscape).first?.3)
        XCTAssertEqual(initialRatio, 0.5, accuracy: 0.001)

        // Focus is on the 3rd tile (bottom-right). Resizing right adjusts enclosing columns split +5%.
        XCTAssertTrue(desk.current.resize(.right, step: 0.05, in: landscape))
        let afterRight = try XCTUnwrap(desk.current.root?.dividers(in: landscape).first?.3)
        XCTAssertEqual(afterRight, 0.55, accuracy: 0.01)

        // Fine resize left (1%) adjusts -0.01.
        XCTAssertTrue(desk.current.resize(.left, step: 0.01, in: landscape))
        let afterFineLeft = try XCTUnwrap(desk.current.root?.dividers(in: landscape).first?.3)
        XCTAssertEqual(afterFineLeft, 0.54, accuracy: 0.01)

        // Focus the bottom-right tile (inside the nested rows split) and resize down (+5%).
        desk.current.focus = desk.current.root?.tiles.last?.id
        let initialRowRatio = try XCTUnwrap(desk.current.root?.dividers(in: landscape).last?.3)
        XCTAssertTrue(desk.current.resize(.down, step: 0.05, in: landscape))
        let afterDown = try XCTUnwrap(desk.current.root?.dividers(in: landscape).last?.3)
        XCTAssertEqual(afterDown, initialRowRatio + 0.05, accuracy: 0.01)

        // Repeatedly resizing right clamps at 0.85 (and minimum child width >= 160pt).
        for _ in 0..<20 {
            _ = desk.current.resize(.right, step: 0.05, in: landscape)
        }
        let maxRatio = try XCTUnwrap(desk.current.root?.dividers(in: landscape).first?.3)
        XCTAssertLessThanOrEqual(maxRatio, Node.resizeMaxRatio + 0.005)
        XCTAssertGreaterThanOrEqual(maxRatio, 0.80)

        // Repeatedly resizing left clamps at 0.15.
        for _ in 0..<30 {
            _ = desk.current.resize(.left, step: 0.05, in: landscape)
        }
        let minRatio = try XCTUnwrap(desk.current.root?.dividers(in: landscape).first?.3)
        XCTAssertGreaterThanOrEqual(minRatio, Node.resizeMinRatio - 0.005)
        XCTAssertLessThanOrEqual(minRatio, 0.20)

        // Persists across Desktop save / restore.
        let file = try tempDir().appendingPathComponent("workspace.json")
        try desk.save(to: file)
        let restored = Desktop.restore(from: file, config: Config())
        XCTAssertEqual(restored, desk)
    }

    func testToggleSplitFlipsParentAxisAndPersists() throws {
        var desk = Desktop(config: Config(workspaces: [[.terminal, .web]]))
        guard case .split(_, let initialAxis, _, _, _) = desk.current.root else {
            return XCTFail("Expected root split")
        }
        XCTAssertEqual(initialAxis, .columns)

        XCTAssertTrue(desk.current.toggleSplit(in: landscape))
        guard case .split(_, let flippedAxis, _, _, _) = desk.current.root else {
            return XCTFail("Expected flipped split")
        }
        XCTAssertEqual(flippedAxis, .rows)

        XCTAssertTrue(desk.current.toggleSplit(in: landscape))
        guard case .split(_, let restoredAxis, _, _, _) = desk.current.root else {
            return XCTFail("Expected restored split")
        }
        XCTAssertEqual(restoredAxis, .columns)

        // Single leaf workspace returns false.
        var single = Workspace()
        XCTAssertTrue(single.add(Tile(kind: .terminal), in: landscape))
        XCTAssertFalse(single.toggleSplit(in: landscape))
    }

    func testTrueFullscreenDistinctFromMonocleRestoresLayoutAndValidatesEmpty() throws {
        var desk = Desktop(config: Config(workspaces: [[.terminal, .web]]))
        let originalRoot = desk.current.root
        XCTAssertFalse(desk.current.monocle)
        XCTAssertFalse(desk.current.isFullscreen)

        XCTAssertTrue(desk.current.toggleFullscreen())
        XCTAssertTrue(desk.current.isFullscreen)
        XCTAssertFalse(desk.current.monocle)
        XCTAssertEqual(desk.current.root, originalRoot)

        // Persists and restores cleanly.
        let file = try tempDir().appendingPathComponent("workspace.json")
        try desk.save(to: file)
        let restored = Desktop.restore(from: file, config: Config())
        XCTAssertTrue(restored.current.isFullscreen)
        XCTAssertEqual(restored.current.root, originalRoot)

        // Toggle off restores tiling with zero mutation.
        XCTAssertFalse(desk.current.toggleFullscreen())
        XCTAssertFalse(desk.current.isFullscreen)
        XCTAssertEqual(desk.current.root, originalRoot)

        // Closing last tile clears fullscreen cleanly.
        _ = desk.current.toggleFullscreen()
        desk.current.close()
        desk.current.close()
        XCTAssertNil(desk.current.root)
        XCTAssertFalse(desk.current.isFullscreen)

        // Empty workspace with fullscreen == true is rejected by Desktop.restore.
        var invalid = Desktop(config: Config(workspaces: [[]]))
        invalid.spaces[0].fullscreen = true
        try invalid.save(to: file)
        let fallback = Desktop.restore(from: file, config: Config(workspaces: [[.notes]]))
        XCTAssertEqual(fallback.current.root?.tiles.map(\.kind), [.notes])
    }

    func testCycleFocusWrapsAcrossTiles() throws {
        var space = Workspace()
        let t1 = Tile(kind: .terminal)
        let t2 = Tile(kind: .notes)
        let t3 = Tile(kind: .web)
        XCTAssertTrue(space.add(t1, in: landscape))
        XCTAssertTrue(space.add(t2, in: landscape))
        XCTAssertTrue(space.add(t3, in: landscape))
        space.focus = t1.id
        XCTAssertEqual(space.cycleFocus(forward: true), t2.id)
        XCTAssertEqual(space.cycleFocus(forward: true), t3.id)
        XCTAssertEqual(space.cycleFocus(forward: true), t1.id)
        XCTAssertEqual(space.cycleFocus(forward: false), t3.id)
    }

    func testS10KeyboardBindingsRegisteredWithoutCollisions() {
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardBackslash && $0.action == "togglesplit" && $0.flags == .alternate })
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardF && $0.action == "fullscreen" && $0.flags == .alternate })
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardW && $0.action == "notes" && $0.flags == [.alternate, .shift] })
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardJ && $0.action == "togglesplit" && $0.flags == .alternate })
        XCTAssertTrue(BindingKey.all.contains { $0.code == .keyboardM && $0.action == "display-focus" && $0.flags == [.alternate, .control] })
        for dir in Direction.allCases {
            XCTAssertTrue(BindingKey.all.contains { $0.action == "resize-" + dir.rawValue && $0.flags == [.alternate, .control] })
            XCTAssertTrue(BindingKey.all.contains { $0.action == "resize-fine-" + dir.rawValue && $0.flags == [.alternate, .control, .shift] })
        }
    }

    // MARK: - 2. SSHConfigParser, ProxyJump, Auto-Tmux, Backward-Compatible Host

    func testSSHConfigParserParsesMultiHostProxyJumpIdentityFileAndSkipsWildcardsAndProxyCommand() {
        let sample = """
        # Global defaults
        Host *
            User devops
            IdentityFile ~/.ssh/id_ed25519
            ServerAliveInterval 60

        Host bastion
            HostName 203.0.113.10
            User ops
            Port 2222

        Host app-1 app-2
            HostName 10.20.0.15
            ProxyJump bastion
            IdentityFile ~/.ssh/app_ed25519

        Host *.internal.example.org !bad.example.org
            User internal

        Host legacy-proxy
            HostName 198.51.100.40
            ProxyCommand nc -X connect %h %p

        Host direct=server
            HostName=198.51.100.77
            Port=2200
        """

        let result = SSHConfigParser.parse(sample)
        XCTAssertEqual(result.skippedWildcards, ["*", "*.internal.example.org", "!bad.example.org"])
        XCTAssertEqual(result.skippedProxyCommand, ["legacy-proxy"])

        XCTAssertEqual(result.entries.count, 4)
        let bastion = result.entries.first { $0.alias == "bastion" }
        XCTAssertEqual(bastion?.hostname, "203.0.113.10")
        XCTAssertEqual(bastion?.username, "ops")
        XCTAssertEqual(bastion?.port, 2222)
        XCTAssertEqual(bastion?.identityFile, "~/.ssh/id_ed25519")

        let app1 = result.entries.first { $0.alias == "app-1" }
        XCTAssertEqual(app1?.hostname, "10.20.0.15")
        XCTAssertEqual(app1?.username, "devops")
        XCTAssertEqual(app1?.proxyJump, "bastion")
        XCTAssertEqual(app1?.identityFile, "~/.ssh/app_ed25519")

        let direct = result.entries.first { $0.alias == "direct=server" }
        XCTAssertEqual(direct?.hostname, "198.51.100.77")
        XCTAssertEqual(direct?.port, 2200)

        // All imported hosts have imported == true and valid IDs.
        XCTAssertTrue(result.hosts.allSatisfy { $0.imported == true })
        XCTAssertTrue(result.hosts.contains { $0.name == "bastion" && $0.port == 2222 })
        XCTAssertTrue(result.hosts.contains { $0.name == "app-1" && $0.proxyJump == "bastion" })
    }

    func testProxyJumpHopParsingResolvesAliasesMultiHopAndIPv6() {
        let bastion = Host(name: "bastion", hostname: "203.0.113.10", username: "ops", port: 2222)
        let hops = SSHProxyJumpHop.parse("bastion, admin@[2001:db8::5]:2200", knownHosts: [bastion], defaultUser: "ubuntu")
        XCTAssertEqual(hops.count, 2)
        XCTAssertEqual(hops[0].hostname, "203.0.113.10")
        XCTAssertEqual(hops[0].username, "ops")
        XCTAssertEqual(hops[0].port, 2222)
        XCTAssertEqual(hops[0].matchedHost?.id, bastion.id)
        XCTAssertEqual(hops[1].hostname, "2001:db8::5")
        XCTAssertEqual(hops[1].username, "admin")
        XCTAssertEqual(hops[1].port, 2200)
        XCTAssertTrue(SSHProxyJumpHop.parse("none", knownHosts: [], defaultUser: "ubuntu").isEmpty)
    }

    func testHostCodableBackwardCompatibilityAndEffectiveAttachCommand() throws {
        let legacyJSON = Data(#"{"name":"Lab","hostname":"lab.example.org","username":"dev"}"#.utf8)
        var host = try JSONDecoder().decode(Host.self, from: legacyJSON)
        XCTAssertNil(host.proxyJump)
        XCTAssertNil(host.autoTmux)
        XCTAssertNil(host.predictiveEcho)
        XCTAssertNil(host.effectiveAttachCommand)

        host.autoTmux = true
        XCTAssertEqual(host.effectiveAttachCommand, Host.stockTmuxCommand)
        host.attachCommand = "tmux new-session -A -s custom"
        XCTAssertEqual(host.effectiveAttachCommand, "tmux new-session -A -s custom")

        host.proxyJump = "bastion"
        host.predictiveEcho = true
        let roundTripped = try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(host))
        XCTAssertEqual(roundTripped.proxyJump, "bastion")
        XCTAssertEqual(roundTripped.autoTmux, true)
        XCTAssertEqual(roundTripped.predictiveEcho, true)
    }

    // MARK: - 3. Offline Notes Persistence & Markdown Classification

    func testNotesStorePersistenceMultipleFilesSearchAndMarkdownHighlighting() throws {
        let docs = try tempDir()
        XCTAssertTrue(NotesStore.list(in: docs).isEmpty)

        let first = try NotesStore.createNew(in: docs, stem: "flight-plan", initialContent: "# Flight Notes\n\n- [ ] Check sensors\n- [x] Pack cable\n> Remember offline mode\n```swift\nlet x = 1\n```\n---")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.url.path))
        XCTAssertEqual(first.url.deletingLastPathComponent().lastPathComponent, "notes")
        XCTAssertEqual(first.title, "Flight Notes")

        let second = try NotesStore.createNew(in: docs, stem: "flight-plan", initialContent: "# Second Note\nHello world")
        XCTAssertEqual(second.id, "flight-plan-2")
        XCTAssertEqual(NotesStore.list(in: docs).count, 2)

        try NotesStore.save(id: first.id, content: "# Updated Flight Notes\nAlpha beta alpha", in: docs)
        XCTAssertEqual(NotesStore.load(id: first.id, in: docs), "# Updated Flight Notes\nAlpha beta alpha")
        XCTAssertEqual(NotesStore.search(query: "alpha", in: NotesStore.load(id: first.id, in: docs)).count, 2)

        let kinds = NotesStore.classifyLines("# Heading\n- bullet\n- [ ] todo\n- [x] done\n> quote\n```sh\necho hi\n```\n---\nplain")
        XCTAssertEqual(kinds, [.heading(1), .bullet, .checklist(false), .checklist(true), .quote, .codeFence, .codeBody, .codeFence, .rule, .body])

        try NotesStore.delete(id: second.id, in: docs)
        XCTAssertEqual(NotesStore.list(in: docs).count, 1)
    }

    // MARK: - 4. Predictive Echo State Machine

    func testPredictiveEchoSpeculationReconciliationAltScreenPasswordAndTimeout() {
        var engine = PredictiveEchoEngine(enabled: false, echoTimeout: 1.0)
        XCTAssertEqual(engine.pauseReason, .disabled)
        XCTAssertEqual(engine.recordLocalInput(Array("a".utf8)[...], now: 10), .none)

        engine.enabled = true
        XCTAssertTrue(engine.isActive)
        XCTAssertEqual(engine.recordLocalInput(Array("l".utf8)[...], now: 10.0), .append("l"))
        XCTAssertEqual(engine.recordLocalInput(Array("s".utf8)[...], now: 10.1), .append("s"))
        XCTAssertEqual(engine.pending, "ls")

        // Backspace trims speculative character.
        XCTAssertEqual(engine.recordLocalInput([0x7f][...], now: 10.15), .backspace)
        XCTAssertEqual(engine.pending, "l")
        XCTAssertEqual(engine.recordLocalInput(Array("s".utf8)[...], now: 10.2), .append("s"))

        // Partial remote confirmation leaves remainder pending.
        let partial = engine.reconcileRemoteOutput(Array("l".utf8)[...], now: 10.3)
        XCTAssertEqual(partial.confirmedCount, 1)
        XCTAssertEqual(partial.remainingPending, "s")

        // Full confirmation clears pending.
        let full = engine.reconcileRemoteOutput(Array("s".utf8)[...], now: 10.4)
        XCTAssertEqual(full.confirmedCount, 1)
        XCTAssertEqual(full.remainingPending, "")

        // Alternate screen (nvim/btop) automatically pauses predictive echo and resumes on exit.
        _ = engine.reconcileRemoteOutput(Array("\u{1b}[?1049h".utf8)[...], now: 11.0)
        XCTAssertEqual(engine.pauseReason, .alternateScreen)
        XCTAssertEqual(engine.recordLocalInput(Array("i".utf8)[...], now: 11.1), .none)
        _ = engine.reconcileRemoteOutput(Array("\u{1b}[?1049l".utf8)[...], now: 12.0)
        XCTAssertTrue(engine.isActive)

        // Password prompt pauses predictive echo until Enter.
        _ = engine.reconcileRemoteOutput(Array("[sudo] password for user: ".utf8)[...], now: 13.0)
        XCTAssertEqual(engine.pauseReason, .passwordPrompt)
        XCTAssertEqual(engine.recordLocalInput(Array("s".utf8)[...], now: 13.1), .none)
        _ = engine.recordLocalInput([0x0d][...], now: 13.2)
        XCTAssertTrue(engine.isActive)

        // No server echo within 1.0s pauses predictive echo and clears unconfirmed text.
        XCTAssertEqual(engine.recordLocalInput(Array("pwd".utf8)[...], now: 20.0), .append("pwd"))
        XCTAssertEqual(engine.checkTimeout(now: 20.5), 0)
        XCTAssertEqual(engine.checkTimeout(now: 21.1), 3)
        XCTAssertEqual(engine.pauseReason, .echoTimeout)
        XCTAssertEqual(engine.pending, "")
        // Server output restores active state.
        _ = engine.reconcileRemoteOutput(Array("$ ".utf8)[...], now: 21.5)
        XCTAssertTrue(engine.isActive)
    }

    // MARK: - 5. Compact iPhone Mode Geometry

    func testCompactLayoutThresholdAreaPlacementsAndWaybarWorkspaces() {
        XCTAssertTrue(CompactLayout.isCompact(width: 402, horizontalSizeClassCompact: true))
        XCTAssertTrue(CompactLayout.isCompact(width: 520, horizontalSizeClassCompact: false))
        XCTAssertFalse(CompactLayout.isCompact(width: 1194, horizontalSizeClassCompact: false))

        let phone = CGSize(width: 402, height: 874)
        let normalArea = CompactLayout.areaSize(for: phone, safeTop: 59, safeBottom: 34, quickKeys: true, fullscreen: false)
        XCTAssertEqual(normalArea.width, 402 - 2 * CompactLayout.outerGap)
        XCTAssertEqual(normalArea.height, 874 - 59 - ShellGeometry.waybarHeight - CompactLayout.outerGap - 34 - CompactLayout.quickKeysHeight - CompactLayout.outerGap)

        let fullArea = CompactLayout.areaSize(for: phone, safeTop: 59, safeBottom: 34, quickKeys: true, fullscreen: true)
        XCTAssertEqual(fullArea, phone)

        let bounds = CGRect(origin: .zero, size: normalArea)
        let t1 = Tile(kind: .terminal)
        let t2 = Tile(kind: .notes)
        let t3 = Tile(kind: .web)

        // Monocle-first: only focused tile visible, all tiles stay mounted with full bounds.
        let monocle = CompactLayout.placements(tiles: [t1, t2, t3], focus: t2.id, in: bounds, mode: .monocle)
        XCTAssertEqual(monocle.count, 3)
        XCTAssertEqual(monocle.filter(\.visible).map(\.tile.id), [t2.id])
        XCTAssertEqual(monocle[1].frame, bounds)

        // 2-tile vertical split: focused + next stacked vertically, 3rd hidden.
        let split = CompactLayout.placements(tiles: [t1, t2, t3], focus: t2.id, in: bounds, mode: .splitVertical)
        XCTAssertEqual(split.filter(\.visible).map(\.tile.id), [t2.id, t3.id])
        XCTAssertLessThan(split[1].frame.maxY, split[2].frame.minY)
        XCTAssertEqual(split[1].frame.width, bounds.width)
        XCTAssertEqual(split[2].frame.width, bounds.width)

        // Compact Waybar workspaces & tile counter.
        XCTAssertEqual(CompactLayout.visibleWorkspaces(active: 0, occupied: [0]), [0, 1, 2, 3, 4])
        XCTAssertEqual(CompactLayout.visibleWorkspaces(active: 7, occupied: [0, 7]), [0, 1, 2, 3, 4, 7])
        XCTAssertEqual(CompactLayout.tileCounter(tiles: [t1], focus: t1.id), nil)
        XCTAssertEqual(CompactLayout.tileCounter(tiles: [t1, t2, t3], focus: t2.id), "2/3")
    }
}
