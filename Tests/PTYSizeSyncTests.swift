import XCTest

final class PTYSizeSyncTests: XCTestCase {
    func testRequestUsesLatestMeasuredGridNotDefault() {
        var s = PTYSizeSync()
        XCTAssertTrue(s.measured(columns: 159, rows: 47))
        XCTAssertEqual(s.requestSize, PTYSize(columns: 159, rows: 47))
    }
    func testZeroSizesIgnored() {
        var s = PTYSizeSync()
        XCTAssertFalse(s.measured(columns: 0, rows: 47))
        XCTAssertFalse(s.measured(columns: 159, rows: 0))
        XCTAssertEqual(s.latest, PTYSize(columns: 80, rows: 24))
    }
    func testNoWindowChangeWithoutChannel() {
        var s = PTYSizeSync()
        s.measured(columns: 159, rows: 47)
        XCTAssertNil(s.pendingWindowChange)
    }
    func testResizeBetweenRequestAndOpenIsReplayed() {
        var s = PTYSizeSync()
        s.measured(columns: 200, rows: 60)
        let requested = s.requestSize
        s.measured(columns: 159, rows: 47)            // layout settled while connecting
        s.channelOpened(requested: requested)
        XCTAssertEqual(s.pendingWindowChange, PTYSize(columns: 159, rows: 47))
        s.windowChangeSent(PTYSize(columns: 159, rows: 47))
        XCTAssertNil(s.pendingWindowChange)
    }
    func testResizePropagatesAndDeduplicates() {
        var s = PTYSizeSync()
        s.measured(columns: 159, rows: 47)
        s.channelOpened(requested: s.requestSize)
        XCTAssertNil(s.pendingWindowChange)
        XCTAssertFalse(s.measured(columns: 159, rows: 47))
        s.measured(columns: 100, rows: 47)
        XCTAssertEqual(s.pendingWindowChange, PTYSize(columns: 100, rows: 47))
    }
    func testReconnectResetsSentToNewRequest() {
        var s = PTYSizeSync()
        s.measured(columns: 159, rows: 47)
        s.channelOpened(requested: s.requestSize)
        s.channelClosed()
        XCTAssertNil(s.pendingWindowChange)
        s.measured(columns: 120, rows: 40)
        s.channelOpened(requested: s.requestSize)
        XCTAssertNil(s.pendingWindowChange)
    }
}
