import XCTest
@testable import OPad

/// Serves tiny fake lists for the catalog URLs; `allow` decides which hosts/paths succeed, `hits` records requests.
final class StubListProtocol: URLProtocol {
    nonisolated(unsafe) static var allow: (URL) -> Bool = { _ in true }
    nonisolated(unsafe) static var hits: [URL] = []
    private static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.lock(); Self.hits.append(url); let ok = Self.allow(url); Self.lock.unlock()
        let body = "[Adblock Plus 2.0]\n||ad-\(abs(url.absoluteString.hashValue)).example^\n"
        let resp = HTTPURLResponse(url: url, statusCode: ok ? 200 : 503, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        if ok { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor final class FilterListTopUpTests: XCTestCase {
    private func makeUpdater() -> FilterListUpdater {
        let updater = FilterListUpdater()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubListProtocol.self]
        updater.session = URLSession(configuration: config)
        updater.directory = FileManager.default.temporaryDirectory.appendingPathComponent("opad-lists-\(UUID().uuidString)")
        StubListProtocol.hits = []
        return updater
    }

    func testPartialInstallSelfHealsToFullCoverage() async {
        let updater = makeUpdater()
        let firstTwo = Set(FilterListCatalog.sources.prefix(2).map(\.url))
        StubListProtocol.allow = { firstTwo.contains($0) }
        await updater.update()
        XCTAssertEqual(updater.missingSources().count, 7)
        XCTAssertEqual(updater.cachedCount, 2)
        XCTAssertNotNil(updater.meta)

        StubListProtocol.allow = { _ in true }
        StubListProtocol.hits = []
        await updater.topUpIfMissing(cooldown: 0)
        XCTAssertTrue(updater.missingSources().isEmpty)
        XCTAssertEqual(updater.cachedCount, 9)
        let fetched = Set(StubListProtocol.hits)
        XCTAssertEqual(fetched, Set(FilterListCatalog.sources.dropFirst(2).map(\.url)), "only the missing lists are fetched")
    }

    func testCompleteCacheIsNotRefetched() async {
        let updater = makeUpdater()
        StubListProtocol.allow = { _ in true }
        await updater.update()
        XCTAssertEqual(updater.cachedCount, 9)
        StubListProtocol.hits = []
        await updater.topUpIfMissing(cooldown: 0)
        XCTAssertTrue(StubListProtocol.hits.isEmpty)
    }

    func testTopUpRespectsCooldown() async {
        let updater = makeUpdater()
        StubListProtocol.allow = { _ in false }
        await updater.topUpIfMissing(cooldown: 60)
        let first = StubListProtocol.hits.count
        await updater.topUpIfMissing(cooldown: 60)
        XCTAssertEqual(StubListProtocol.hits.count, first)
    }

    func testTransientFailureIsRetriedOnce() async {
        let url = FilterListCatalog.sources[0].url
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubListProtocol.self]
        StubListProtocol.hits = []
        StubListProtocol.allow = { _ in StubListProtocol.hits.count > 1 }
        let text = await FilterListUpdater.downloadWithRetry(url, session: URLSession(configuration: config), delay: .milliseconds(10))
        XCTAssertNotNil(text)
    }
}
