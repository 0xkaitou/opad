import CryptoKit
import XCTest

/// Every Web tile shares one persistent store; only an ephemeral tile gets a throwaway one. The old per-app stores'
/// names are reproduced exactly, and their cookies are copied once without overwriting newer ones.
final class WebDataStorePolicyTests: XCTestCase {
    private func cookie(_ name: String, _ value: String = "v", domain: String = ".example.com", path: String = "/",
                        expires: Date? = nil) -> HTTPCookie {
        var props: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if let expires { props[.expires] = expires }
        return HTTPCookie(properties: props)!
    }

    func testStoreSelection() {
        XCTAssertEqual(WebDataStorePolicy.store(ephemeral: false), .shared)
        XCTAssertEqual(WebDataStorePolicy.store(ephemeral: true), .ephemeral)
    }

    func testLegacyIdentifierMatchesTheOldPerAppStore() {
        // The old code took the first 16 bytes of SHA-256(url) as the store UUID.
        let url = "https://mail.example.com/"
        let id = WebDataStorePolicy.legacyIdentifier(for: url)
        XCTAssertEqual(id, WebDataStorePolicy.legacyIdentifier(for: url), "stable")
        XCTAssertNotEqual(id, WebDataStorePolicy.legacyIdentifier(for: "https://chat.example.com/"))
        let hex = id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        XCTAssertTrue(sha256Hex(url).hasPrefix(hex))
    }

    func testLegacyStoresAreDistinctAndOrdered() {
        let a = "https://a.example.com", b = "https://b.example.com"
        XCTAssertEqual(WebDataStorePolicy.legacyStores(webAppURLs: [a, " ", b, " \(a) "]),
                       [WebDataStorePolicy.legacyIdentifier(for: a), WebDataStorePolicy.legacyIdentifier(for: b)])
        XCTAssertEqual(WebDataStorePolicy.legacyStores(webAppURLs: []), [])
    }

    func testCookieCopyNeverOverwritesAndSkipsExpired() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let legacy = [cookie("sid", "old"), cookie("pref"), cookie("gone", expires: now.addingTimeInterval(-1)),
                      cookie("keep", expires: now.addingTimeInterval(3600)), cookie("pref", "dup"),
                      cookie("sid", domain: ".other.example.com")]
        let existing = [cookie("sid", "newer"), cookie("PREF", domain: ".EXAMPLE.com")]
        let copied = WebDataStorePolicy.cookiesToCopy(legacy: legacy, existing: existing, now: now)
        XCTAssertEqual(copied.map(\.name), ["pref", "keep", "sid"])
        XCTAssertEqual(copied.first?.value, "v", "the first legacy copy wins over a later duplicate")
        XCTAssertEqual(copied.last?.domain, ".other.example.com", "same name on another domain is another cookie")
    }

    func testCookieKeyNormalizesDomainAndEmptyPath() {
        XCTAssertEqual(WebDataStorePolicy.CookieKey(name: "a", domain: ".Example.COM", path: ""),
                       WebDataStorePolicy.CookieKey(name: "a", domain: ".example.com", path: "/"))
        XCTAssertNotEqual(WebDataStorePolicy.CookieKey(name: "a", domain: "x", path: "/"),
                          WebDataStorePolicy.CookieKey(name: "A", domain: "x", path: "/"))
    }

    private func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
