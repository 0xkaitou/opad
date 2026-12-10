import WebKit
import XCTest
@testable import OPad

/// The one-time copy reads only legacy stores that exist, copies their cookies into the target without replacing
/// the target's own, and leaves the legacy store as it was. Tiles wait for it, then load.
@MainActor final class WebStoreMigrationTests: XCTestCase {
    private func cookie(_ name: String, _ value: String) -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: ".migration.example", .path: "/",
                                .expires: Date().addingTimeInterval(3600)])!
    }

    func testCopiesLegacyCookiesWithoutOverwriting() async throws {
        let legacyID = UUID(), targetID = UUID(), missingID = UUID()
        let legacy = WKWebsiteDataStore(forIdentifier: legacyID)
        let target = WKWebsiteDataStore(forIdentifier: targetID)
        await legacy.httpCookieStore.setCookie(cookie("sid", "legacy"))
        await legacy.httpCookieStore.setCookie(cookie("theme", "dark"))
        await target.httpCookieStore.setCookie(cookie("sid", "fresh"))

        let copied = await WebStoreMigration.migrate([missingID, legacyID], available: [legacyID], into: target)
        XCTAssertEqual(copied, 1)
        let after = await target.httpCookieStore.allCookies().filter { $0.domain == ".migration.example" }
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: after.map { ($0.name, $0.value) }), ["sid": "fresh", "theme": "dark"])
        let legacyAfter = await legacy.httpCookieStore.allCookies().filter { $0.domain == ".migration.example" }
        XCTAssertEqual(legacyAfter.count, 2, "non-destructive")
        let none = await WebStoreMigration.migrate([missingID], available: [], into: target)
        XCTAssertEqual(none, 0)

        // Clean up: empty both test stores (removing the folders fails while the network process holds them).
        for store in [legacy, target] {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
    }

    func testTilesWaitOnlyWhileItRuns() {
        let migration = WebStoreMigration()
        let suite = "opad-webstore-\(UUID().uuidString)"
        let defaults = try! XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        migration.defaults = defaults

        var ran = 0
        migration.whenReady { ran += 1 }
        XCTAssertEqual(ran, 1, "nothing running: load at once")
        migration.start(webAppURLs: [])
        XCTAssertFalse(migration.running, "no web apps, nothing to copy")
        XCTAssertFalse(defaults.bool(forKey: WebDataStorePolicy.migrationKey), "and the flag stays unset for later")

        defaults.set(true, forKey: WebDataStorePolicy.migrationKey)
        migration.start(webAppURLs: ["https://app.example.com"])
        XCTAssertFalse(migration.running, "done once, never again")
    }

    func testRunsOnceThenReleasesWaitingTiles() async throws {
        let migration = WebStoreMigration()
        let suite = "opad-webstore-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        migration.defaults = defaults

        migration.start(webAppURLs: ["https://never-configured.example.com/\(UUID().uuidString)"])
        XCTAssertTrue(migration.running)
        var ran = false
        migration.whenReady { ran = true }
        XCTAssertFalse(ran, "the first load waits")
        for _ in 0..<100 where !ran { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(ran)
        XCTAssertTrue(defaults.bool(forKey: WebDataStorePolicy.migrationKey))
    }
}
