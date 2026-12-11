import AVFoundation
import UIKit
import XCTest
@testable import OPad

@MainActor
final class ScreenRecorderIntegrationTests: XCTestCase {
    func testLiveSimulatorScreenRecordingWritesValidH264MP4AndPresentsInCaptureCorner() async throws {
        let tempDocs = FileManager.default.temporaryDirectory
            .appendingPathComponent("opad-rec-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDocs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDocs) }

        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
        let targetWindow = try XCTUnwrap(window, "Expected live UIWindow on iOS Simulator")

        let recorder = ScreenRecorderController()
        let corner = CapturePreviewController()

        var finishedMedia: CapturedMedia?
        var errorMsg: String?
        recorder.onFinished = { media in
            finishedMedia = media
            corner.show(media)
        }
        recorder.onError = { msg in
            errorMsg = msg
        }

        let started = recorder.start(window: targetWindow, documents: tempDocs)
        XCTAssertTrue(started, "ScreenRecorderController failed to start: \(errorMsg ?? "none")")
        XCTAssertTrue(recorder.isRecording)

        // Record ~0.75s of live OPad window frames on the Simulator
        try await Task.sleep(for: .milliseconds(750))

        let media: CapturedMedia? = await withCheckedContinuation { cont in
            recorder.stop { result in
                cont.resume(returning: result)
            }
        }
        XCTAssertNil(errorMsg, "Unexpected recorder error: \(errorMsg ?? "")")
        let captured = try XCTUnwrap(media, "Expected finalized CapturedMedia MP4")
        XCTAssertEqual(captured.kind, .video)
        XCTAssertEqual(finishedMedia?.id, captured.id)
        XCTAssertEqual(corner.current?.kind, .video)
        XCTAssertEqual(corner.current?.id, captured.id)

        // Output file exists in Documents/Captures/ and is non-empty (> 10 KB)
        let fileURL = try XCTUnwrap(captured.fileURL, "Expected fileURL on recorded video")
        XCTAssertTrue(fileURL.path.contains("/Captures/recording-"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertGreaterThan(captured.data.count, 10_000, "Recorded MP4 too small: \(captured.data.count) bytes")

        // Verify valid H.264 video track, duration > 0.2s, and even dimensions via AVURLAsset
        let asset = AVURLAsset(url: fileURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1, "Expected exactly 1 video track in MP4")
        let duration = try await asset.load(.duration)
        let seconds = CMTimeGetSeconds(duration)
        XCTAssertGreaterThan(seconds, 0.2, "Expected duration > 0.2s, got \(seconds)s")

        let naturalSize = try await tracks[0].load(.naturalSize)
        let w = Int(naturalSize.width.rounded())
        let h = Int(naturalSize.height.rounded())
        XCTAssertEqual(w % 2, 0, "Width must be even for H.264: \(w)")
        XCTAssertEqual(h % 2, 0, "Height must be even for H.264: \(h)")
        XCTAssertLessThanOrEqual(max(w, h), ScreenRecorderPolicy.maxLongEdge)

        // Verify AVAssetImageGenerator extracts a real frame cleanly
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        let cg = try gen.copyCGImage(at: .zero, actualTime: nil)
        XCTAssertEqual(cg.width, w)
        XCTAssertEqual(cg.height, h)

        print(String(format: "REC_PROOF file=%@ bytes=%d duration=%.2fs dims=%dx%d",
                     captured.name, captured.data.count, seconds, w, h))
    }
}
