import XCTest

/// Dictation's auto-mute of web pages that are capturing the microphone, the shared audio-session policy, and the
/// bar's web-microphone indicator.
final class WebMicTests: XCTestCase {
    private let prime: AnyHashable = "prime"
    private let onDevice: AnyHashable = "on-device"

    func testPrimeThenPromoteThenStopMutesOnceAndRestores() {
        var muter = WebMicMuter<Int>()
        var states: [Int: WebMicState] = [1: .active]
        XCTAssertEqual(muter.acquire(prime, states: states), [1])
        states[1] = .muted
        // The prime capture is promoted: the same holder, nothing more to mute.
        XCTAssertEqual(muter.acquire(prime, states: states), [])
        XCTAssertEqual(muter.release(prime, states: states), [1])
        XCTAssertTrue(muter.mutedByDictation.isEmpty)
        XCTAssertFalse(muter.isHolding)
    }

    func testPrimeCancelledUnderTheHoldThresholdRestores() {
        var muter = WebMicMuter<Int>()
        XCTAssertEqual(muter.acquire(prime, states: [1: .active]), [1])
        XCTAssertEqual(muter.release(prime, states: [1: .muted]), [1])
    }

    func testAPageAlreadyMutedOrNotCapturingIsNeverTouched() {
        var muter = WebMicMuter<Int>()
        XCTAssertEqual(muter.acquire(prime, states: [1: .muted, 2: .none]), [])
        XCTAssertEqual(muter.release(prime, states: [1: .muted, 2: .none]), [])
    }

    func testEveryCapturingPageMutesAndAllComeBack() {
        var muter = WebMicMuter<Int>()
        let muted = muter.acquire(prime, states: [1: .active, 2: .active, 3: .muted, 4: .none])
        XCTAssertEqual(Set(muted), [1, 2])
        XCTAssertEqual(Set(muter.release(prime, states: [1: .muted, 2: .muted, 3: .muted, 4: .none])), [1, 2])
    }

    func testOverlappingHoldersRestoreOnlyWhenTheLastLetsGo() {
        var muter = WebMicMuter<Int>()
        XCTAssertEqual(muter.acquire(prime, states: [1: .active]), [1])
        XCTAssertEqual(muter.acquire(onDevice, states: [1: .muted]), [])
        XCTAssertEqual(muter.release(prime, states: [1: .muted]), [])
        XCTAssertEqual(muter.release(onDevice, states: [1: .muted]), [1])
        // A second release of the same holder (cancel after stop) gives nothing back twice.
        XCTAssertEqual(muter.release(onDevice, states: [1: .muted]), [])
    }

    func testAPageThatGoesAwayOrStopsCapturingIsNotRestored() {
        var muter = WebMicMuter<Int>()
        _ = muter.acquire(prime, states: [1: .active, 2: .active])
        muter.forget(1)
        XCTAssertNil(muter.changed(2, to: .none))
        XCTAssertEqual(muter.release(prime, states: [2: .none]), [])
    }

    func testAPageUnmutedOrStartingDuringDictationIsMutedAndGivenBack() {
        var muter = WebMicMuter<Int>()
        _ = muter.acquire(prime, states: [:])
        XCTAssertEqual(muter.changed(5, to: .active), .muted)
        XCTAssertEqual(muter.release(prime, states: [5: .muted]), [5])
        // Outside dictation a page going live is left alone.
        XCTAssertNil(muter.changed(5, to: .active))
    }

    func testAPageTheUserUnmutesAfterDictationIsNotForcedBack() {
        var muter = WebMicMuter<Int>()
        _ = muter.acquire(prime, states: [1: .active])
        XCTAssertNil(muter.changed(1, to: .muted), "WebKit confirms the mute")
        // Already live again when dictation ends (WebKit reported it live): there is nothing to give back.
        XCTAssertEqual(muter.release(prime, states: [1: .active]), [])
    }

    func testAudioPolicySharesTheSessionOnlyWhileAPageCaptures() {
        let shared = DictationAudioPolicy.choose(webStates: [.none, .active])
        XCTAssertEqual(shared, .sharedWithWebCapture)
        XCTAssertTrue(shared.playsBack); XCTAssertTrue(shared.mixesWithOthers)
        XCTAssertFalse(shared.ducksOthers); XCTAssertFalse(shared.deactivatesOnStop); XCTAssertFalse(shared.measurementMode)
        XCTAssertEqual(DictationAudioPolicy.choose(webStates: [.muted]), .sharedWithWebCapture)

        let solo = DictationAudioPolicy.choose(webStates: [.none])
        XCTAssertEqual(solo, .solo)
        XCTAssertEqual(DictationAudioPolicy.choose(webStates: []), .solo)
        XCTAssertTrue(solo.playsBack); XCTAssertTrue(solo.mixesWithOthers)
        XCTAssertFalse(solo.ducksOthers); XCTAssertTrue(solo.deactivatesOnStop); XCTAssertFalse(solo.measurementMode)
    }

    /// Boss on bcc1934: with Instant Dictation off, the first dictation paused the video he was watching. Neither
    /// policy may pause, duck or quiet other audio; only the solo one gives the session back (so the mic dot clears).
    func testDictatingNeverPausesOrQuietsOtherAudio() {
        for policy in [DictationAudioPolicy.solo, .sharedWithWebCapture] {
            XCTAssertFalse(policy.pausesOtherAudio, "\(policy)")
            XCTAssertFalse(policy.ducksOthers, "\(policy)")
            XCTAssertTrue(policy.playsBack, "\(policy)")
            XCTAssertFalse(policy.measurementMode, "\(policy): measurement mode lowers playback")
        }
        XCTAssertTrue(DictationAudioPolicy.solo.deactivatesOnStop)
        XCTAssertFalse(DictationAudioPolicy.sharedWithWebCapture.deactivatesOnStop, "a live call keeps the session")
        XCTAssertFalse(DictationAudioPolicy.solo.allowsBluetoothHandsFree, "headphones stay in stereo")
        XCTAssertTrue(DictationAudioPolicy.sharedWithWebCapture.allowsBluetoothHandsFree)
    }

    func testIndicatorShowsOnlyWhileAPageCaptures() {
        XCTAssertNil(WebMicIndicator.look(states: [], dictationMuted: false))
        XCTAssertNil(WebMicIndicator.look(states: [.none, .none], dictationMuted: true))
        XCTAssertEqual(WebMicIndicator.look(states: [.active], dictationMuted: false), .live)
        XCTAssertEqual(WebMicIndicator.look(states: [.active, .muted], dictationMuted: true), .live)
        XCTAssertEqual(WebMicIndicator.look(states: [.muted], dictationMuted: true), .mutedByDictation)
        XCTAssertEqual(WebMicIndicator.look(states: [.muted, .none], dictationMuted: false), .muted)
    }
}
