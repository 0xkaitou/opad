import XCTest

final class WebPresetMatchTests: XCTestCase {
    func testPresetMatchRequiresHostAndPort() {
        let a = WebPreset(name: "A", url: "https://example.test:3774/app")
        let b = WebPreset(name: "B", url: "https://example.test:5443/")
        let apps = [a, b]
        XCTAssertEqual(WebPresetMatch.preset(for: "https://example.test:5443/inputs/x", in: apps), b)
        XCTAssertEqual(WebPresetMatch.preset(for: "https://example.test:3774/draft/1", in: apps), a)
        XCTAssertNil(WebPresetMatch.preset(for: "https://example.test:9999/", in: apps))
        XCTAssertNil(WebPresetMatch.preset(for: "https://example.test/", in: apps))
        XCTAssertEqual(WebPresetMatch.preset(for: "https://example.test:3774/app", in: apps), a)
    }
}
