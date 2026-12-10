import UIKit
import XCTest
@testable import OPad

/// Batch B r5 P2: a selected range's grabbers were drawn over the screensaver and the lock. Covering the screen switches
/// every selection display off; uncovering brings the same selection back.
@MainActor final class BatchBR5IntegrationTests: XCTestCase {
    private func displays(in view: UIView) -> [UITextSelectionDisplayInteraction] {
        view.interactions.compactMap { $0 as? UITextSelectionDisplayInteraction } + view.subviews.flatMap { displays(in: $0) }
    }

    func testSaverAndLockHideTheSelectionUntilBothAreGone() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { EditMenus.restoreSelections(for: .saver); EditMenus.restoreSelections(for: .lock); window.isHidden = true; previous?.makeKey() }
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let editor = UITextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        editor.text = "# Top line selected\nsecond line"
        host.view.addSubview(editor)
        XCTAssertTrue(editor.becomeFirstResponder())
        editor.selectedRange = NSRange(location: 2, length: 8)
        try await Task.sleep(for: .milliseconds(300))
        let shown = displays(in: window).filter(\.isActivated)
        XCTAssertFalse(shown.isEmpty, "a selected range has an active selection display: \(displays(in: window).count) found")

        EditMenus.hideSelections(for: .saver)
        EditMenus.hideSelections(for: .lock)
        XCTAssertTrue(displays(in: window).allSatisfy { !$0.isActivated }, "no grabbers over the saver or lock")
        EditMenus.restoreSelections(for: .saver)
        XCTAssertTrue(displays(in: window).allSatisfy { !$0.isActivated }, "still locked: still hidden")
        EditMenus.restoreSelections(for: .lock)
        XCTAssertTrue(shown.allSatisfy(\.isActivated), "unlocked: the selection shows again")
        XCTAssertEqual(editor.selectedRange, NSRange(location: 2, length: 8), "the selection itself is kept")
    }
}
