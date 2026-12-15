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
    @Published private(set) var recordingMicActive: Bool = false
    @Published private(set) var activeCropRect: CGRect? = nil

    var isRecording: Bool { state.isRecording }
    var startedAt: Date? { state.startedAt }

    /// Called on `@MainActor` when a recording starts or stops (drives floating corner Recording Pill).
    var onRecordingStateChanged: ((Bool, Date?) -> Void)?
    /// Called on `@MainActor` when a recording finishes writing a valid `.mp4`.
    var onFinished: ((CapturedMedia) -> Void)?
    /// Called on `@MainActor` when a recording cannot start or encounters an error.
    var onError: ((String) -> Void)?

    private final class WriterBox: @unchecked Sendable {
        let queue = DispatchQueue(label: "org.omarchypad.screenrecorder.writer", qos: .userInitiated)
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let audioInput: AVAssetWriterInput?
        let outputURL: URL
        let width: Int
        let height: Int
        let fileName: String
        private let lock = NSLock()
        private var busy = false
        private var closed = false
        private var sessionStarted = false
        private var lastPTS: CMTime = .invalid
        private var lastAudioPTS: CMTime = .invalid
        private var frameCount: Int = 0

        init(outputURL: URL, fileName: String, width: Int, height: Int, includeAudio: Bool = false) throws {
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

            var attachedAudio: AVAssetWriterInput?
            if includeAudio {
                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44100.0,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96_000
                ]
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true
                if writer.canAdd(aInput) {
                    writer.add(aInput)
                    attachedAudio = aInput
                }
            }

            guard writer.startWriting() else {
                throw writer.error ?? NSError(domain: "OPadScreenRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter failed to start"])
            }
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
            self.audioInput = attachedAudio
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

        func appendAudio(_ sampleBuffer: CMSampleBuffer) {
            queue.async { [weak self] in
                guard let self, let audioInput = self.audioInput else { return }
                self.lock.lock()
                let isClosed = self.closed
                self.lock.unlock()
                guard !isClosed,
                      self.sessionStarted,
                      self.writer.status == .writing,
                      audioInput.isReadyForMoreMediaData else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                guard pts.isValid else { return }
                if self.lastAudioPTS.isValid && CMTimeCompare(pts, self.lastAudioPTS) <= 0 {
                    return
                }
                if audioInput.append(sampleBuffer) {
                    self.lastAudioPTS = pts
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
                self.audioInput?.markAsFinished()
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
    private var audioEngine: AVAudioEngine?
    private var audioStartWallTime: CFAbsoluteTime = 0
    private var firstTickTimestamp: CFTimeInterval?
    private var lastElapsedSecond: Int = -1
    private var stopCompletions: [(CapturedMedia?) -> Void] = []

    /// Toggles screen recording: starts if idle, stops & finalizes if recording.
    func toggle(window: UIWindow?, documents: URL, cropRect: CGRect? = nil, recordMic: Bool = false) {
        switch state {
        case .idle:
            start(window: window, documents: documents, cropRect: cropRect, recordMic: recordMic)
        case .recording:
            stop()
        case .finalizing:
            break
        }
    }

    /// Starts recording `window` (optionally cropped to `cropRect` in window points, with optional native
    /// `AVAudioEngine` microphone AAC track) into `Documents/Captures/recording-YYYYMMDD-HHMMSS.mp4`.
    @discardableResult
    func start(
        window: UIWindow?,
        documents: URL,
        cropRect: CGRect? = nil,
        recordMic: Bool = false
    ) -> Bool {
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

        // Clamp optional crop rectangle cleanly inside window bounds.
        let effectiveCrop: CGRect?
        if let cropRect {
            let clamped = cropRect.intersection(window.bounds).integral
            effectiveCrop = (clamped.width >= 16 && clamped.height >= 16) ? clamped : nil
        } else {
            effectiveCrop = nil
        }

        let sourceSize = effectiveCrop?.size ?? window.bounds.size
        let dims = ScreenRecorderPolicy.outputDimensions(
            sourceWidth: sourceSize.width,
            sourceHeight: sourceSize.height,
            scale: window.screen.scale
        )
        let name = ScreenRecorderPolicy.fileName()
        let outURL = capturesDir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: outURL)

        // Enable native mic AAC track only when requested and microphone access is already granted
        // (avoids blocking Guided Access; if undetermined, prompt asynchronously for next time).
        var micAttached = false
        if recordMic {
            let perm = AVAudioApplication.shared.recordPermission
            if perm == .granted {
                micAttached = true
            } else if perm == .undetermined {
                AVAudioApplication.requestRecordPermission { _ in }
            }
        }

        let box: WriterBox
        do {
            box = try WriterBox(
                outputURL: outURL,
                fileName: name,
                width: dims.width,
                height: dims.height,
                includeAudio: micAttached
            )
        } catch {
            onError?("Could not start screen recording: \(error.localizedDescription)")
            return false
        }

        if micAttached {
            if !startMicCapture(into: box) {
                micAttached = false
            }
        }

        let startedAt = Date()
        self.targetWindow = window
        self.activeCropRect = effectiveCrop
        self.recordingMicActive = micAttached
        self.writerBox = box
        self.firstTickTimestamp = nil
        self.lastElapsedSecond = 0
        self.elapsedText = "00:00"
        self.state = .recording(startedAt: startedAt)
        self.onRecordingStateChanged?(true, startedAt)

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
        ServiceLog.write("screen-recorder started \(dims.width)x\(dims.height) mic=\(micAttached) crop=\(effectiveCrop != nil) -> \(name)")
        return true
    }

    /// Attaches a real-time `AVAudioEngine` mic tap and feeds mono PCM `CMSampleBuffer`s to `box.audioInput`.
    private func startMicCapture(into box: WriterBox) -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            ServiceLog.write("screen-recorder mic session error: \(error.localizedDescription)")
            return false
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            return false
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 44100.0,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            return false
        }

        let startWall = CFAbsoluteTimeGetCurrent()
        self.audioStartWallTime = startWall
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { buffer, _ in
            let ratio = targetFormat.sampleRate / hwFormat.sampleRate
            let outFrames = AVAudioFrameCount(max(1, ceil(Double(buffer.frameLength) * ratio)))
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else { return }
            var supplied = false
            var convErr: NSError?
            let status = converter.convert(to: converted, error: &convErr) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, converted.frameLength > 0 else { return }
            let elapsed = max(0, CFAbsoluteTimeGetCurrent() - startWall)
            let pts = CMTime(seconds: elapsed, preferredTimescale: 44100)
            if let sb = Self.makeSampleBuffer(from: converted, pts: pts) {
                box.appendAudio(sb)
            }
        }
        do {
            try engine.start()
            self.audioEngine = engine
            return true
        } catch {
            inputNode.removeTap(onBus: 0)
            ServiceLog.write("screen-recorder mic engine failed: \(error.localizedDescription)")
            return false
        }
    }

    private func stopMicCapture() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
    }

    private nonisolated static func makeSampleBuffer(from pcm: AVAudioPCMBuffer, pts: CMTime) -> CMSampleBuffer? {
        let frameCount = CMItemCount(pcm.frameLength)
        guard frameCount > 0 else { return nil }
        var formatDesc: CMAudioFormatDescription?
        let asbd = pcm.format.streamDescription
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        ) == noErr, let formatDesc else { return nil }

        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: Int32(pcm.format.sampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sb = sampleBuffer else { return nil }

        guard CMSampleBufferSetDataBufferFromAudioBufferList(
            sb,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: pcm.audioBufferList
        ) == noErr else { return nil }
        return sb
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
        stopMicCapture()
        targetWindow = nil
        activeCropRect = nil
        recordingMicActive = false
        onRecordingStateChanged?(false, nil)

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
        let crop = activeCropRect ?? bounds
        ctx.translateBy(x: 0, y: CGFloat(box.height))
        ctx.scaleBy(x: CGFloat(box.width) / max(1, crop.width), y: -CGFloat(box.height) / max(1, crop.height))
        ctx.translateBy(x: -crop.minX, y: -crop.minY)

        UIGraphicsPushContext(ctx)
        window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        UIGraphicsPopContext()

        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        box.markBusy()
        let pts = CMTime(seconds: elapsed, preferredTimescale: 600)
        box.append(pixelBuffer, pts: pts)
    }
}
