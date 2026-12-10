import SwiftUI
import XCTest
@testable import OPad

@MainActor
final class CalendarPopupTests: XCTestCase {
    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso + "T12:00:00Z")! }
    private func host(_ now: Date) -> UIHostingController<AnyView> {
        let theme = Theme.current("builtin:tokyo-night")
        let h = UIHostingController(rootView: AnyView(CalendarPopup(theme: theme, now: now).fixedSize()))
        h.view.backgroundColor = UIColor(white: 0.1, alpha: 1)
        let size = h.sizeThatFits(in: CGSize(width: 800, height: 1200))
        h.view.frame = CGRect(origin: .zero, size: size)
        h.view.layoutIfNeeded()
        return h
    }

    /// Six rows always: February (4 real weeks) and December must give the popup the identical size, so it never jumps between months.
    func testPopupHeightIsIdenticalInEveryMonth() {
        let sizes = ["2026-02-10", "2026-12-01", "2027-05-20", "2024-02-29"].map { host(date($0)).view.bounds.size }
        XCTAssertTrue(sizes.allSatisfy { $0 == sizes[0] }, "\(sizes)")
        XCTAssertEqual(sizes[0].width, 426 + 28, accuracy: 0.5)   // upstream grid width + 14 pt panel padding either side
    }

    func testRendersProofImage() throws {
        let h = host(date("2026-12-01"))
        let window = UIWindow(frame: h.view.bounds); window.rootViewController = h; window.makeKeyAndVisible()
        h.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: h.view.bounds.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 2; return f }()).image { _ in
            h.view.drawHierarchy(in: h.view.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        try png.write(to: URL(fileURLWithPath: "/tmp/calendar-sim.png"))
        XCTAssertGreaterThan(png.count, 5_000)
    }
}
