import AVFoundation
import WebKit
import XCTest
@testable import OPad

/// The web microphone tracker through real web views (capture states scripted through its seams, since the
/// simulator has no call to join): dictation's holders mute and restore pages, the session policy follows the
/// pages, popups and tiles register and unregister, and the bar indicator follows along.
@MainActor final class WebMicTrackerTests: XCTestCase {
    private var tracker: WebMicTracker { WebMicTracker.shared }
    private var scripted: [ObjectIdentifier: WebMicState] = [:]
    private var calls: [(ObjectIdentifier, WebMicState)] = []
    private var applied: [DictationAudioPolicy] = []
    private var deactivations = 0
    private var savedApply: ((DictationAudioPolicy) throws -> Void)!
    private var savedDeactivate: (() -> Void)!

    override func setUp() {
        tracker.reset()
        scripted = [:]; calls = []; applied = []; deactivations = 0
        tracker.readState = { [unowned self] in self.scripted[ObjectIdentifier($0)] ?? .none }
        // WebKit answers a mute by reporting the new state through KVO; the seam does the same at once.
        tracker.setState = { [unowned self] view, state in
            let key = ObjectIdentifier(view)
            self.calls.append((key, state))
            self.scripted[key] = state
            self.tracker.update(key, to: state)
        }
        savedApply = DictationAudioSession.apply
        savedDeactivate = DictationAudioSession.deactivate
        DictationAudioSession.apply = { [unowned self] in self.applied.append($0) }
        DictationAudioSession.deactivate = { [unowned self] in self.deactivations += 1 }
    }

    override func tearDown() {
        tracker.reset()
        tracker.readState = { WebMicTracker.state(of: $0.microphoneCaptureState) }
        tracker.setState = { view, state in view.setMicrophoneCaptureState(state == .muted ? .muted : .active, completionHandler: nil) }
        DictationAudioSession.apply = savedApply
        DictationAudioSession.deactivate = savedDeactivate
    }

    private func page(_ state: WebMicState, tile: UUID = UUID()) -> TileWebView {
        let web = TileWebView(frame: .zero, configuration: WKWebViewConfiguration())
        scripted[ObjectIdentifier(web)] = state
        web.micTile = tile
        return web
    }

    private func state(_ web: WKWebView) -> WebMicState? { tracker.states[ObjectIdentifier(web)] }

    func testPrimePromoteStopMutesThePageAndGivesItBack() throws {
        let call = page(.active)
        XCTAssertEqual(tracker.indicator, .live)
        // Key down: the prime capture takes the mic.
        let policy = try DictationAudioSession.enter("prime")
        XCTAssertEqual(policy, .sharedWithWebCapture)
        XCTAssertEqual(applied, [.sharedWithWebCapture])
        XCTAssertEqual(state(call), .muted)
        XCTAssertEqual(tracker.indicator, .mutedByDictation)
        // Promoted (same capture, same holder), then stopped.
        _ = try DictationAudioSession.enter("prime")
        DictationAudioSession.leave("prime", startedWith: policy)
        XCTAssertEqual(state(call), .active)
        XCTAssertEqual(calls.map(\.1), [.muted, .active])
        XCTAssertEqual(deactivations, 0, "a call in a page must not be interrupted")
        XCTAssertEqual(tracker.indicator, .live)
    }

    func testCancelUnderTheHoldThresholdGivesThePageBack() throws {
        let call = page(.active)
        let policy = try DictationAudioSession.enter("prime")
        DictationAudioSession.leave("prime", startedWith: policy)
        XCTAssertEqual(state(call), .active)
        XCTAssertFalse(tracker.dictationHolds)
    }

    func testAPageMutedByTheUserStaysMuted() throws {
        let call = page(.muted)
        XCTAssertEqual(tracker.indicator, .muted)
        let policy = try DictationAudioSession.enter("prime")
        DictationAudioSession.leave("prime", startedWith: policy)
        XCTAssertEqual(state(call), .muted)
        XCTAssertTrue(calls.isEmpty)
    }

    func testEveryCapturingPageMutesAndComesBack() throws {
        let a = page(.active), b = page(.active), quiet = page(.none)
        let policy = try DictationAudioSession.enter("http")
        XCTAssertEqual(state(a), .muted); XCTAssertEqual(state(b), .muted); XCTAssertEqual(state(quiet), WebMicState.none)
        DictationAudioSession.leave("http", startedWith: policy)
        XCTAssertEqual(state(a), .active); XCTAssertEqual(state(b), .active); XCTAssertEqual(state(quiet), WebMicState.none)
    }

    func testWithoutACapturingPageDictationHasTheSessionAloneAndDeactivates() throws {
        let quiet = page(.none)
        defer { withExtendedLifetime(quiet) {} }
        let policy = try DictationAudioSession.enter("on-device")
        XCTAssertEqual(policy, .solo)
        // The warm standby's session: playing video and music keep going (Boss on bcc1934, Instant Dictation off).
        XCTAssertEqual(policy.category, .playAndRecord)
        XCTAssertEqual(policy.mode, .default)
        XCTAssertEqual(policy.options, [.mixWithOthers, .defaultToSpeaker])
        DictationAudioSession.leave("on-device", startedWith: policy)
        XCTAssertEqual(deactivations, 1)
        XCTAssertNil(tracker.indicator)
    }

    func testSharedSessionPlaysAndRecordsWithoutDucking() {
        let shared = DictationAudioPolicy.sharedWithWebCapture
        XCTAssertEqual(shared.category, .playAndRecord)
        XCTAssertEqual(shared.mode, .default)
        XCTAssertTrue(shared.options.contains(.mixWithOthers))
        XCTAssertTrue(shared.options.contains(.defaultToSpeaker))
        XCTAssertFalse(shared.options.contains(.duckOthers))
    }

    /// The cold start on the audio queue (Instant Dictation off) sets up the same mixable session as the main thread.
    func testTheColdStartOffTheMainThreadKeepsPlaybackGoing() throws {
        let done = expectation(description: "audio queue")
        var policy: DictationAudioPolicy?
        DispatchQueue.global().async {
            policy = try? DictationAudioSession.prepareFromAnyThread("cold")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(policy, .solo)
        let session = AVAudioSession.sharedInstance()
        XCTAssertEqual(session.category, .playAndRecord)
        XCTAssertTrue(session.categoryOptions.contains(.mixWithOthers))
        XCTAssertFalse(session.categoryOptions.contains(.duckOthers))
        try? session.setActive(false)
    }

    func testAPageThatStartsCapturingDuringDictationIsMutedThenRestored() throws {
        let late = page(.none)
        let policy = try DictationAudioSession.enter("prime")
        scripted[ObjectIdentifier(late)] = .active
        tracker.update(ObjectIdentifier(late), to: .active)
        XCTAssertEqual(state(late), .muted)
        DictationAudioSession.leave("prime", startedWith: policy)
        XCTAssertEqual(state(late), .active)
    }

    func testClosingAPageForgetsItAndTheIndicatorGoes() throws {
        let tile = UUID()
        let call = page(.active, tile: tile)
        XCTAssertEqual(tracker.capturingTile, tile)
        _ = try DictationAudioSession.enter("prime")
        call.micTile = nil
        XCTAssertNil(tracker.indicator)
        XCTAssertNil(tracker.capturingTile)
        DictationAudioSession.leave("prime", startedWith: .sharedWithWebCapture)
        XCTAssertEqual(calls.map(\.1), [.muted], "a closed page is never unmuted")
    }

    func testIndicatorPointsAtTheLiveTileFirst() {
        let quiet = UUID(), live = UUID()
        let pages = [page(.muted, tile: quiet), page(.active, tile: live)]
        defer { withExtendedLifetime(pages) {} }
        XCTAssertEqual(tracker.capturingTile, live)
        XCTAssertEqual(tracker.tileStates[quiet], .muted)
    }

    func testCaptureStateFollowsWebKitsEnum() {
        XCTAssertEqual(WebMicTracker.state(of: .active), .active)
        XCTAssertEqual(WebMicTracker.state(of: .muted), .muted)
        XCTAssertEqual(WebMicTracker.state(of: .none), WebMicState.none)
    }
}
