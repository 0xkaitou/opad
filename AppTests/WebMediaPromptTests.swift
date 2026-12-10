import XCTest
import WebKit
@testable import OPad

@MainActor
final class WebMediaPromptTests: XCTestCase {
    func testKindMapping() {
        XCTAssertEqual(WebMediaPrompter.kind(.microphone), .microphone)
        XCTAssertEqual(WebMediaPrompter.kind(.camera), .camera)
        XCTAssertEqual(WebMediaPrompter.kind(.cameraAndMicrophone), .microphoneAndCamera)
    }
    /// A remembered grant answers the WebKit handler synchronously, with no prompt and no queue.
    func testRememberedGrantRepliesImmediately() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        let store = WebMediaPermissionStore(defaults: d, key: "k")
        store.setDecision(origin: "https://example.com", kind: .microphone, decision: .allow)
        let resolver = WebMediaRequestResolver(store: store)
        var got: Bool?
        resolver.resolve(origin: "https://example.com", kind: .microphone, ask: { _ in XCTFail("prompted") }, reply: { got = $0 })
        XCTAssertEqual(got, true)
    }
    func testCoordinatorImplementsMediaDelegate() {
        XCTAssertTrue(BrowserTile.Coordinator.instancesRespond(to: #selector(WKUIDelegate.webView(_:requestMediaCapturePermissionFor:initiatedByFrame:type:decisionHandler:))))
    }
}
