import XCTest

/// The unified capture card: one card, three shapes (preview, modes, recording), the mode keys, the configured
/// actions, the countdown and the opt-in skin.
final class CaptureCardTests: XCTestCase {
    func testTheListWinsThenThePreviewThenThePill() {
        XCTAssertEqual(CaptureCardShape.of(preview: false, picking: false, recording: false), .hidden)
        XCTAssertEqual(CaptureCardShape.of(preview: false, picking: false, recording: true), .recording)
        XCTAssertEqual(CaptureCardShape.of(preview: true, picking: false, recording: true), .preview)
        XCTAssertEqual(CaptureCardShape.of(preview: true, picking: true, recording: true), .modes)
    }

    func testModesAndTheirKeys() {
        XCTAssertEqual(CaptureMode.allCases.map(\.key), ["W", "F", "L", "S", "H", "R"])
        XCTAssertEqual(CaptureMode.available(hostEnabled: false), [.window, .full, .long, .screenRecord])
        XCTAssertEqual(CaptureMode.available(hostEnabled: true), CaptureMode.allCases)
        XCTAssertEqual(CaptureMode.window.action, "capture-annotate")
        XCTAssertEqual(CaptureMode.full.action, "capture-workspace")
    }

    func testThePickerMovesWrapsAndRuns() {
        var picker = CaptureModePicker(modes: CaptureMode.allCases)
        XCTAssertEqual(picker.current, .window, "Return alone takes the window")
        XCTAssertEqual(picker.press(.up), .stay)
        XCTAssertEqual(picker.current, .record, "up from the top wraps")
        XCTAssertEqual(picker.press(.down), .stay)
        XCTAssertEqual(picker.press(.down), .stay)
        XCTAssertEqual(picker.press(.enter), .run(.full))
        XCTAssertEqual(picker.press(.letter("l")), .run(.long), "letters in either case")
        XCTAssertEqual(picker.press(.letter("h")), .run(.scroll), "host scroll uses H")
        XCTAssertEqual(picker.press(.other), .stay)
        XCTAssertEqual(picker.press(.escape), .cancel)
        var local = CaptureModePicker(modes: [.window, .full])
        XCTAssertEqual(local.press(.letter("R")), .stay, "a host mode is not there without a host")
        XCTAssertEqual(CaptureModePicker(modes: []).modes, [.window], "never empty")
    }

    func testConfiguredActionsPickAndOrder() {
        let available = ["annotate", "copy", "terminal"]
        XCTAssertEqual(CaptureActionList.resolve(configured: nil, available: available), available)
        XCTAssertEqual(CaptureActionList.resolve(configured: [], available: available), available)
        XCTAssertEqual(CaptureActionList.resolve(configured: [" Copy ", "annotate", "board", "copy"], available: available), ["copy", "annotate"])
        XCTAssertEqual(CaptureActionList.resolve(configured: ["board"], available: available), available)
    }

    func testTheConfigKeepsItsActions() throws {
        let json = #"{"hostCommand":"cap {mode}","actions":["annotate","board"]}"#
        let config = try JSONDecoder().decode(CaptureConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.actions, ["annotate", "board"])
        XCTAssertNil(try JSONDecoder().decode(CaptureConfig.self, from: Data("{}".utf8)).actions)
    }

    func testCountdownAndClock() {
        let start = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(CaptureCountdown.remaining(since: start, lifetime: 8, now: start), 1)
        XCTAssertEqual(CaptureCountdown.remaining(since: start, lifetime: 8, now: start.addingTimeInterval(2)), 0.75)
        XCTAssertEqual(CaptureCountdown.remaining(since: start, lifetime: 8, now: start.addingTimeInterval(20)), 0)
        XCTAssertEqual(CaptureCountdown.remaining(since: start, lifetime: 0, now: start), 0)
        XCTAssertEqual(CaptureCountdown.clock(7.9), "0:07")
        XCTAssertEqual(CaptureCountdown.clock(723), "12:03")
        XCTAssertEqual(CaptureCountdown.clock(-3), "0:00")
    }

    func testSkinColorsAndLimits() throws {
        let rgb = try XCTUnwrap(CaptureSkin.rgba("#ff8000"))
        XCTAssertEqual(rgb.0, 1); XCTAssertEqual(rgb.1, 128.0 / 255, accuracy: 0.0001); XCTAssertEqual(rgb.2, 0); XCTAssertEqual(rgb.3, 1)
        XCTAssertEqual(try XCTUnwrap(CaptureSkin.rgba("00000080")).3, 128.0 / 255, accuracy: 0.0001)
        for bad in [nil, "", "#fff", "#gg0000", "red", "#12345", "#1234567890"] { XCTAssertNil(CaptureSkin.rgba(bad), "\(bad ?? "nil")") }
        XCTAssertEqual(CaptureSkin().width, 2, "Omarchy's border")
        XCTAssertEqual(CaptureSkin().radius, 0, "square corners")
        XCTAssertEqual(CaptureSkin(borderWidth: -1, cornerRadius: 99).width, 0)
        XCTAssertEqual(CaptureSkin(borderWidth: -1, cornerRadius: 99).radius, 16)
    }

    func testTheSkinFileIsOptInAndSmall() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(CaptureSkin.load(from: dir), "no file, no skin")
        let file = dir.appendingPathComponent(CaptureSkin.fileName)
        try Data(##"{"foreground":"#eeeeee"}"##.utf8).write(to: file)
        XCTAssertEqual(CaptureSkin.load(from: dir), CaptureSkin(foreground: "#eeeeee"))
        try Data("not json".utf8).write(to: file)
        XCTAssertNil(CaptureSkin.load(from: dir))
        try Data(repeating: 0x20, count: 20 * 1024).write(to: file)
        XCTAssertNil(CaptureSkin.load(from: dir), "over 16 KB is ignored")
    }
}
