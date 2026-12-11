import XCTest
@testable import OPad


@MainActor final class DisplayCoordinatorTests: XCTestCase {
    func testTwoSceneRoutingAndDurableSingleScreenRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let tablet = WindowManager(storage:directory), monitor = WindowManager(storage:directory)
        let c = DisplayCoordinator()
        c.connect(tablet,external:false)
        c.connect(monitor,external:true)
        XCTAssertEqual(tablet.visibleSpaces,Array(5..<9)); XCTAssertEqual(monitor.visibleSpaces,Array(0..<5))
        tablet.run("ws3",hardware:true); tablet.run("web",hardware:true)
        XCTAssertEqual(monitor.currentTile?.kind,.web); XCTAssertEqual(monitor.desk.active,2)
        tablet.run("display-move",hardware:true)
        XCTAssertEqual(tablet.currentTile?.kind,.web)
        XCTAssertNil(monitor.currentTile)
        tablet.run("ws1",hardware:true)
        tablet.run("pencil",hardware:true)
        XCTAssertEqual(tablet.currentTile?.kind,.pencil)
        tablet.run("display-move",hardware:true)
        XCTAssertEqual(tablet.notice,"Sketch stays on iPad")
        let ids = Set(tablet.desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] })
        c.disconnect(monitor)
        XCTAssertEqual(tablet.visibleSpaces,Array(0..<9))
        XCTAssertEqual(Set(Desktop.restore(from:tablet.stateFile,config:Config()).spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] }),ids)
    }
}

extension DisplayCoordinatorTests {
    func testSceneLocalScratchpadsAndUncleanRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tablet = WindowManager(storage: directory), monitor = WindowManager(storage: directory)
        let c = DisplayCoordinator()
        c.connect(monitor, external: true)
        c.connect(tablet, external: false)
        tablet.run("scratchpad")
        let localID = try XCTUnwrap(tablet.currentTile?.id)
        tablet.run("ws4", hardware: true)
        tablet.run("scratchpad", hardware: true)
        let remoteID = try XCTUnwrap(monitor.currentTile?.id)
        XCTAssertNotEqual(localID, remoteID)
        XCTAssertEqual(tablet.desk.scratchpad?.tile.id, localID)
        c.flushPersistence(sync: true)
        let saved = Desktop.restore(from: tablet.stateFile, config: Config())
        XCTAssertEqual(saved.displayMemory?.externalScratchpad?.tile.id, remoteID)
        XCTAssertEqual(saved.displayMemory?.externalWorkspace, 3)

        // Simulate relaunch with just the tablet. The removed monitor's scratch
        // is parked in a regular workspace until the monitor reconnects.
        let reopened = WindowManager(storage: directory)
        let later = DisplayCoordinator()
        later.connect(reopened, external: false)
        XCTAssertEqual(reopened.desk.scratchpad?.tile.id, localID)
        XCTAssertEqual(reopened.desk.spaces.flatMap { $0.root?.tiles ?? [] }.filter { $0.id == remoteID }.count, 1)
        let replacement = WindowManager(storage: directory)
        later.connect(replacement, external: true)
        XCTAssertEqual(replacement.currentTile?.id, remoteID)
        XCTAssertEqual(replacement.desk.active, 3)
        XCTAssertEqual(reopened.desk.spaces.flatMap { $0.root?.tiles ?? [] }.filter { $0.id == remoteID }.count, 0)
        later.disconnect(replacement)
        XCTAssertEqual(reopened.desk.spaces.flatMap { $0.root?.tiles ?? [] }.filter { $0.id == remoteID }.count, 1)
    }

    func testPlainInputTargetsExternalTerminalAndKeyboardFocusReturnsToTablet() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tablet = WindowManager(storage: directory), monitor = WindowManager(storage: directory)
        let c = DisplayCoordinator()
        c.connect(tablet, external: false)
        c.connect(monitor, external: true)
        tablet.run("ws4", hardware: true)
        tablet.run("terminal", hardware: true)
        let id = try XCTUnwrap(monitor.currentTile?.id)
        XCTAssertTrue(c.inputTarget(for: tablet) === monitor)
        let input = expectation(forNotification: Notification.Name("opad.quickTerminalInput"), object: nil) { note in
            (note.object as? UUID) == id && (note.userInfo?["data"] as? Data) == Data("A".utf8)
        }
        XCTAssertTrue(c.relay(.keyboardA, text: "A", flags: .shift, to: monitor))
        wait(for: [input], timeout: 1)
        XCTAssertEqual(DisplayCoordinator.terminalBytes(.keyboardC, text: "c", flags: .control), Data([3]))
        XCTAssertEqual(DisplayCoordinator.terminalBytes(.keyboardUpArrow, text: "", flags: []), Data([27,91,65]))
        tablet.run("display-focus", hardware: true)
        XCTAssertTrue(c.inputTarget(for: tablet) === tablet)
    }
}
