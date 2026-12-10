import XCTest

final class DrawableSizeTests: XCTestCase {
    func testDrawableIsBoundsTimesWindowScaleNotNativeScale() {
        let px = DrawableSize.pixels(bounds: CGSize(width: 1351.5, height: 912), scale: 2)
        XCTAssertEqual(px.width, 2703); XCTAssertEqual(px.height, 1824)
    }
    func testDegenerateBoundsClampToOnePixel() {
        XCTAssertEqual(DrawableSize.pixels(bounds: .zero, scale: 2), CGSize(width: 1, height: 1))
    }
}
