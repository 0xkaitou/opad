import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import UIKit

/// Native in-app OPad screen recorder (`CADisplayLink` -> recycled `CVPixelBufferPool` -> off-MainActor
/// `AVAssetWriter` H.264 faststart `.mp4`). Zero `RPScreenRecorder` popups so it works 100% inside
/// Guided Access and on iOS Simulator without interrupting the active workspace.
@MainActor
final class ScreenRecorderController: ObservableObject {
    @Published private(set) var state: ScreenRecorderState = .idle
    @Published private(set) var elapsedText: String = "00:00"

    var isRecording: Bool { state.isRecording }
    var startedAt: Date? { state.startedAt }

    /// Called on `@MainActor` when a recording finishes writing a valid `.mp4`.
    var onFinished: ((CapturedMedia) -> Void)?
    /// Called on `@MainActor` when a recording cannot start or encounters an error.
    var onError: ((String) -> Void)?

    private final class WriterBox: @unchecked Sendable {
        let queue = DispatchQueue(label: "org.omarchypad.screenrecorder.writer", qos: .userInitiated)
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let outputURL: URL
        let width: Int
        let height: Int
        let fileName: String
        private let lock = NSLock()
        private var busy = false
        private var closed = false
        private var sessionStarted = false
        private var lastPTS: CMTime = .invalid
        private var frameCount: Int = 0

        init(outputURL: URL, fileName: String, width: Int, height: Int) throws {
            self.outputURL = outputURL
            self.fileName = fileName
            self.width = width
            self.height = height
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true

            let compression: [String: Any] = [
                AVVideoAverageBitRateKey: ScreenRecorderPolicy.targetBitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: ScreenRecorderPolicy.targetFPS * 2
            ]
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: compression
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true

            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: attrs
            )
            guard writer.canAdd(input) else {
                throw NSError(domain: "OPadScreenRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot attach H.264 writer input"])
            }
            writer.add(input)
            guard writer.startWriting() else {
                throw writer.error ?? NSError(domain: "OPadScreenRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter failed to start"])
            }
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
        }

        func canAcceptFrame() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return !closed && !busy && input.isReadyForMoreMediaData
        }

        func markBusy() {
            lock.lock()
            busy = true
            lock.unlock()
        }

        func createPixelBuffer() -> CVPixelBuffer? {
            if let pool = adaptor.pixelBufferPool {
                var buf: CVPixelBuffer?
                if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buf) == kCVReturnSuccess, let buf {
                    return buf
                }
            }
            var fallback: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ]
            if CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &fallback
            ) == kCVReturnSuccess {
                return fallback
            }
            return nil
        }

        func append(_ buffer: CVPixelBuffer, pts: CMTime) {
            queue.async { [weak self] in
                guard let self else { return }
                defer {
                    self.lock.lock()
                    self.busy = false
                    self.lock.unlock()
                }
                self.lock.lock()
                let isClosed = self.closed
                self.lock.unlock()
                guard !isClosed, self.writer.status == .writing, self.input.isReadyForMoreMediaData else { return }

                var effectivePTS = pts
                if !self.sessionStarted {
                    self.writer.startSession(atSourceTime: effectivePTS)
                    self.sessionStarted = true
                } else if self.lastPTS.isValid && CMTimeCompare(effectivePTS, self.lastPTS) <= 0 {
                    effectivePTS = CMTimeAdd(self.lastPTS, CMTime(value: 1, timescale: 600))
                }
                if self.adaptor.append(buffer, withPresentationTime: effectivePTS) {
                    self.lastPTS = effectivePTS
                    self.frameCount += 1
                }
            }
        }

        func finish(completion: @escaping @Sendable (Result<(URL, Int, Int, String, Int), Error>) -> Void) {
            lock.lock()
            if closed {
                lock.unlock()
                return
            }
            closed = true
            lock.unlock()

            queue.async {
                if !self.sessionStarted {
                    self.writer.cancelWriting()
                    try? FileManager.default.removeItem(at: self.outputURL)
                    completion(.failure(NSError(
                        domain: "OPadScreenRecorder",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "No video frames were captured"]
                    )))
                    return
                }
                self.input.markAsFinished()
                self.writer.finishWriting {
                    if self.writer.status == .completed {
                        completion(.success((self.outputURL, self.width, self.height, self.fileName, self.frameCount)))
                    } else {
                        let err = self.writer.error ?? NSError(
                            domain: "OPadScreenRecorder",
                            code: 4,
                            userInfo: [NSLocalizedDescriptionKey: "Screen recording failed to finalize"]
                        )
                        try? FileManager.default.removeItem(at: self.outputURL)
                        completion(.failure(err))
                    }
                }
            }
        }
    }

    private weak var targetWindow: UIWindow?
    private var displayLink: CADisplayLink?
    private var writerBox: WriterBox?
    private var firstTickTimestamp: CFTimeInterval?
    private var lastElapsedSecond: Int = -1
    private var stopCompletions: [(CapturedMedia?) -> Void] = []

    /// Toggles screen recording: starts if idle, stops & finalizes if recording.
    func toggle(window: UIWindow?, documents: URL) {
        switch state {
        case .idle:
            start(window: window, documents: documents)
        case .recording:
            stop()
        case .finalizing:
            break
        }
    }

    /// Starts recording `window` into `Documents/Captures/recording-YYYYMMDD-HHMMSS.mp4`.
    @discardableResult
    func start(window: UIWindow?, documents: URL) -> Bool {
        guard state == .idle else { return false }
        guard let window, window.bounds.width >= 2, window.bounds.height >= 2 else {
            onError?("Screen recording unavailable: no active window")
            return false
        }

        let capturesDir = ScreenRecorderPolicy.capturesDirectory(in: documents)
        do {
            try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
        } catch {
            onError?("Could not create Captures folder: \(error.localizedDescription)")
            return false
        }

        guard ScreenRecorderPolicy.hasSufficientDiskSpace(at: capturesDir) else {
            onError?("Not enough free disk space to start screen recording")
            return false
        }

        let dims = ScreenRecorderPolicy.outputDimensions(
            sourceWidth: window.bounds.width,
            sourceHeight: window.bounds.height,
            scale: window.screen.scale
        )
        let name = ScreenRecorderPolicy.fileName()
        let outURL = capturesDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: outURL)

        let box: WriterBox
        do {
            box = try WriterBox(outputURL: outURL, fileName: name, width: dims.width, height: dims.height)
        } catch {
            onError?("Could not start screen recording: \(error.localizedDescription)")
            return false
        }

        self.targetWindow = window
        self.writerBox = box
        self.firstTickTimestamp = nil
        self.lastElapsedSecond = 0
        self.elapsedText = "00:00"
        self.state = .recording(startedAt: Date())

        let link = CADisplayLink(target: self, selector: #selector(handleTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: Float(max(15, ScreenRecorderPolicy.targetFPS / 2)),
            maximum: Float(ScreenRecorderPolicy.targetFPS),
            preferred: Float(ScreenRecorderPolicy.targetFPS)
        )
        link.add(to: .main, forMode: .common)
        self.displayLink = link

        // Capture an immediate initial frame so very short recordings always have >= 1 valid frame.
        captureFrame(window: window, box: box, elapsed: 0)
        ServiceLog.write("screen-recorder started \(dims.width)x\(dims.height) -> \(name)")
        return true
    }

    /// Stops recording and finalizes the faststart `.mp4` atomically. Safe to call on background/resign.
    func stop(completion: ((CapturedMedia?) -> Void)? = nil) {
        if let completion {
            stopCompletions.append(completion)
        }
        guard case .recording = state else {
            if state == .idle {
                let cbs = stopCompletions
                stopCompletions.removeAll()
                cbs.forEach { $0(nil) }
            }
            return
        }
        state = .finalizing
        displayLink?.invalidate()
        displayLink = nil
        targetWindow = nil

        guard let box = writerBox else {
            state = .idle
            elapsedText = "00:00"
            let cbs = stopCompletions
            stopCompletions.removeAll()
            cbs.forEach { $0(nil) }
            return
        }
        writerBox = nil

        box.finish { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.state = .idle
                self.elapsedText = "00:00"
                self.firstTickTimestamp = nil
                self.lastElapsedSecond = -1

                let cbs = self.stopCompletions
                self.stopCompletions.removeAll()

                switch result {
                case .success(let (url, width, height, name, frames)):
                    do {
                        let data = try Data(contentsOf: url, options: .mappedIfSafe)
                        let media = CapturedMedia(
                            kind: .video,
                            data: data,
                            width: width,
                            height: height,
                            name: name,
                            fileURL: url
                        )
                        ServiceLog.write("screen-recorder finished \(name) frames=\(frames) bytes=\(data.count)")
                        self.onFinished?(media)
                        cbs.forEach { $0(media) }
                    } catch {
                        self.onError?("Could not read finished recording: \(error.localizedDescription)")
                        cbs.forEach { $0(nil) }
                    }
                case .failure(let err):
                    ServiceLog.write("screen-recorder failed: \(err.localizedDescription)")
                    self.onError?(err.localizedDescription)
                    cbs.forEach { $0(nil) }
                }
            }
        }
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        guard case .recording(let startedAt) = state,
              let window = targetWindow,
              let box = writerBox else {
            return
        }

        let ts = link.timestamp
        if firstTickTimestamp == nil {
            firstTickTimestamp = ts
        }
        let elapsed = max(0, ts - (firstTickTimestamp ?? ts))
        let sec = Int(Date().timeIntervalSince(startedAt))
        if sec != lastElapsedSecond {
            lastElapsedSecond = sec
            elapsedText = ScreenRecorderPolicy.formatElapsed(TimeInterval(sec))
        }

        if elapsed >= ScreenRecorderPolicy.maxDurationSeconds {
            stop()
            return
        }

        captureFrame(window: window, box: box, elapsed: elapsed)
    }

    private func captureFrame(window: UIWindow, box: WriterBox, elapsed: TimeInterval) {
        guard box.canAcceptFrame() else { return }
        guard let pixelBuffer = box.createPixelBuffer() else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            return
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: box.width,
            height: box.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            return
        }

        let bounds = window.bounds
        ctx.translateBy(x: 0, y: CGFloat(box.height))
        ctx.scaleBy(x: CGFloat(box.width) / max(1, bounds.width), y: -CGFloat(box.height) / max(1, bounds.height))

        UIGraphicsPushContext(ctx)
        window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        UIGraphicsPopContext()

        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        box.markBusy()
        let pts = CMTime(seconds: elapsed, preferredTimescale: 600)
        box.append(pixelBuffer, pts: pts)
    }
}
