import XCTest

final class WorkspaceSlideTests: XCTestCase {
    func testDirection() {
        XCTAssertEqual(WorkspaceSlide.direction(from: 0, to: 1), .left)
        XCTAssertEqual(WorkspaceSlide.direction(from: 4, to: 2), .right)
        XCTAssertEqual(WorkspaceSlide.direction(from: 3, to: 3), .none)
    }
    func testOffsetsPlaceNeighboursOffscreen() {
        XCTAssertEqual(WorkspaceSlide.offset(space: 2, active: 2, width: 1000), 0)
        XCTAssertEqual(WorkspaceSlide.offset(space: 3, active: 2, width: 1000), 1000)
        XCTAssertEqual(WorkspaceSlide.offset(space: 0, active: 2, width: 1000), -2000)
    }
    func testPreference() {
        XCTAssertTrue(WorkspaceSlide.isEnabled(preference: nil))
        XCTAssertTrue(WorkspaceSlide.isEnabled(preference: "slide"))
        XCTAssertFalse(WorkspaceSlide.isEnabled(preference: "none"))
        XCTAssertFalse(WorkspaceSlide.isEnabled(preference: "NONE"))
    }
    func testConfigDecodes() throws {
        let c = try JSONDecoder().decode(Config.self, from: Data(#"{"wm":{"workspaceTransition":"none"}}"#.utf8))
        XCTAssertEqual(c.wm?.workspaceTransition, "none")
    }
}
