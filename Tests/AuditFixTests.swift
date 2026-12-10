import CoreGraphics
import XCTest

/// Core rules behind the b8d759f simulator audit fixes.
final class AuditFixTests: XCTestCase {
    func testColumnLayoutFitsAHalfWidthTile() {
        for available in [300.0, 406, 590, 800, 1200] {
            for count in 1...6 {
                let layout = FilesColumnLayout(available: available, count: count)
                XCTAssertGreaterThanOrEqual(layout.visible, 1)
                XCTAssertLessThanOrEqual(layout.visible, count)
                XCTAssertLessThanOrEqual(Double(layout.visible) * (layout.width + 1), available + 0.5,
                                         "\(count) columns in \(available) pt never run off the left edge")
                XCTAssertLessThanOrEqual(layout.width, 220)
            }
        }
        let half = FilesColumnLayout(available: 406, count: 3)
        XCTAssertEqual(half.visible, 2, "a half-width tile shows the deepest columns that fit")
        XCTAssertGreaterThanOrEqual(half.width, 160)
        XCTAssertEqual(FilesColumnLayout(available: 1200, count: 2).width, 220, "wide tiles keep the preferred width")
    }

    func testTrimHandleFollowsTheFingerNotItsOwnDrift() {
        // The drag maps the finger's place on the track, so the same place always gives the same time.
        XCTAssertEqual(TrimRange.seconds(atTrackX: 10, trackWidth: 420, handle: 20, duration: 10), 0, accuracy: 1e-9)
        XCTAssertEqual(TrimRange.seconds(atTrackX: 410, trackWidth: 420, handle: 20, duration: 10), 10, accuracy: 1e-9)
        XCTAssertEqual(TrimRange.seconds(atTrackX: 210, trackWidth: 420, handle: 20, duration: 10), 5, accuracy: 1e-9)
        XCTAssertEqual(TrimRange.seconds(atTrackX: -50, trackWidth: 420, handle: 20, duration: 10), 0)
        XCTAssertEqual(TrimRange.seconds(atTrackX: 900, trackWidth: 420, handle: 20, duration: 10), 10)
    }

    func testFriendlyPathsHideTheSandbox() {
        let docs = "/private/var/mobile/Containers/Data/Application/0A1B2C3D-0000-1111-2222-333344445555/Documents"
        XCTAssertEqual(FilesPathText.friendly(docs, documents: docs, hostName: nil), "~")
        XCTAssertEqual(FilesPathText.friendly(docs + "/Notes/a.md", documents: docs, hostName: nil), "~/Notes/a.md")
        let tmp = "/private/var/mobile/Containers/Data/Application/0A1B2C3D-0000-1111-2222-333344445555/tmp/x"
        XCTAssertFalse(FilesPathText.friendly(tmp, documents: docs, hostName: nil).contains("0A1B2C3D"))
        XCTAssertEqual(FilesPathText.friendly("/home/me", documents: docs, hostName: "box"), "box:/home/me")
        XCTAssertEqual(FilesPathText.itemCount(0), "0 items")
        XCTAssertEqual(FilesPathText.itemCount(1), "1 item")
        XCTAssertEqual(FilesPathText.itemCount(12), "12 items")
    }

    func testCalculatorPrettyOperators() {
        XCTAssertEqual(CalcFormat.pretty("2*pi/4"), "2×π÷4")
    }
}
