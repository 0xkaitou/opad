import XCTest

final class SketchToolbarTests: XCTestCase {
    func testTheToolbarSavesTheSketchAsPNGAndSVG() {
        let export = SketchToolbarItem.export
        XCTAssertTrue(SketchToolbarItem.allCases.contains(export))
        XCTAssertEqual(export.label, "Save PNG + SVG")
        XCTAssertEqual(export.symbol, "square.and.arrow.down")
        XCTAssertFalse(export.isDrawingTool, "saving never swaps the pen")
    }

    func testDrawingToolsKeepTheirCanvasIndices() {
        XCTAssertEqual(SketchToolbarItem.allCases.filter(\.isDrawingTool), [.pen, .marker, .eraser, .lasso])
        XCTAssertEqual(SketchToolbarItem.allCases.map(\.rawValue), Array(0..<SketchToolbarItem.allCases.count))
        XCTAssertEqual(SketchToolbarItem.allCases.map(\.label),
                       ["Pen", "Marker", "Eraser", "Lasso", "Undo", "Redo", "Clear", "Copy", "Send to terminal", "Save PNG + SVG"])
        XCTAssertEqual(Set(SketchToolbarItem.allCases.map(\.symbol)).count, SketchToolbarItem.allCases.count)
    }
}
