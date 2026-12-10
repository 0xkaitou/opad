import CoreLocation
import XCTest
@testable import OPad

/// Regression: Boss tapped Allow in the Network panel and nothing happened. The usage string must ship, the request must
/// go to a manager the app keeps, and a tap that gets no prompt must end in Settings.
@MainActor
final class WiFiNameAskerTests: XCTestCase {
    private final class FakeLocation: LocationAuthorizing {
        var authorizationStatus: CLAuthorizationStatus = .notDetermined
        weak var delegate: CLLocationManagerDelegate?
        var requests = 0
        func requestWhenInUseAuthorization() { requests += 1 }
    }

    private func asker(_ fake: FakeLocation, services: Bool = true) -> (WiFiNameAsker, () -> Int) {
        let asker = WiFiNameAsker(manager: fake)
        var settings = 0
        asker.servicesEnabled = { services }
        asker.openSettings = { settings += 1 }
        asker.promptWait = 0.05
        return (asker, { settings })
    }
    private func wait(_ seconds: TimeInterval = 0.2) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func testInfoPlistExplainsLocation() throws {
        let text = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") as? String)
        XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty)
        XCTAssertTrue(text.contains("Wi-Fi"), text)
    }

    func testAllowAsksTheRetainedManagerOnce() {
        let fake = FakeLocation()
        let (asker, settings) = asker(fake)
        XCTAssertTrue(asker.manager === fake, "the asker keeps its manager")
        XCTAssertTrue(fake.delegate === asker, "answers come back to the asker")
        XCTAssertEqual(asker.access, .notDetermined)
        asker.allow()
        XCTAssertEqual(fake.requests, 1)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)  // the prompt is up
        wait()
        XCTAssertEqual(settings(), 0, "a shown prompt is left to the user")
        asker.allow()
        XCTAssertEqual(fake.requests, 1, "a second request in one launch is a silent no-op in iPadOS, so it is not sent")
        XCTAssertEqual(settings(), 1, "it opens Settings instead")
    }

    func testNoPromptFallsBackToSettings() {
        let fake = FakeLocation()
        let (asker, settings) = asker(fake)
        var changes = 0
        asker.onChange = { changes += 1 }
        asker.allow()
        wait()
        XCTAssertEqual(fake.requests, 1)
        XCTAssertEqual(settings(), 1, "no prompt appeared within the wait: Settings opens")
        XCTAssertFalse(asker.message.isEmpty)
        XCTAssertGreaterThan(changes, 0)
    }

    func testAnAnswerWithinTheWaitIsKept() {
        let fake = FakeLocation()
        let (asker, settings) = asker(fake)
        asker.allow()
        fake.authorizationStatus = .authorizedWhenInUse
        wait()
        XCTAssertEqual(asker.access, .allowed)
        XCTAssertEqual(settings(), 0)
    }

    func testDeniedAndServicesOffOpenSettingsWithoutAsking() {
        let denied = FakeLocation(); denied.authorizationStatus = .denied
        let (a, aSettings) = asker(denied)
        XCTAssertEqual(a.access, .denied)
        a.allow()
        XCTAssertEqual(denied.requests, 0)
        XCTAssertEqual(aSettings(), 1)

        let off = FakeLocation()
        let (b, bSettings) = asker(off, services: false)
        b.allow()
        XCTAssertEqual(b.access, .servicesOff)
        XCTAssertEqual(off.requests, 0)
        XCTAssertEqual(bSettings(), 1)
        XCTAssertTrue(b.message.contains("Location Services"))
    }
}
