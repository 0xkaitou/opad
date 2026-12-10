import Foundation
import SwiftUI
import Network
import AVFoundation
import CoreMedia
import VideoToolbox
import Citadel
import Crypto
import NIOCore
import NIOSSH
import UIKit

// MARK: - Low-Latency PCM16 Audio Player (48 kHz Stereo, 5 ms Frames)

/// Plays 48 kHz interleaved PCM16 LE stereo packets from OPS1 (`0x10`) using a real-time
/// `AVAudioSourceNode` pulling from a lock-protected `PCMFloatRingBuffer`.
/// Never touches `AVAudioEngine` in `init()`: activates `AVAudioSession(.playback)` first on `start()`,
/// then builds & connects a fresh `AVAudioEngine` graph so iPadOS audio route changes never stall playback.
final class GameStreamAudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.omarchypad.gamestream.audio", qos: .userInteractive)
    private let ringBuffer = PCMFloatRingBuffer()
    private let format: AVAudioFormat

    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var started = false
    private var muted = false
    private var configObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var pendingRebuild: DispatchWorkItem?

    init() {
        format = AVAudioFormat(
            standardFormatWithSampleRate: Double(OPS1.defaultAudioSampleRate),
            channels: AVAudioChannelCount(OPS1.defaultAudioChannels)
        )!
    }

    deinit {
        pendingRebuild?.cancel()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        engine?.stop()
    }

    func setMuted(_ mute: Bool) {
        ringBuffer.setMuted(mute)
        queue.async { [weak self] in
            guard let self else { return }
            self.muted = mute
            self.engine?.mainMixerNode.outputVolume = mute ? 0 : 1
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.started = true
            self.ringBuffer.reset()
            self.activateSessionLocked()
            self.buildAndStartEngineLocked()
            self.installRouteObserverLocked()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.started = false
            self.pendingRebuild?.cancel()
            self.pendingRebuild = nil
            self.teardownEngineLocked()
            if let routeObserver = self.routeObserver {
                NotificationCenter.default.removeObserver(routeObserver)
                self.routeObserver = nil
            }
            self.ringBuffer.reset()
        }
    }

    func enqueue(pcm16 data: Data, sampleFrames: Int) {
        guard !data.isEmpty, sampleFrames > 0 else { return }
        // Directly feed the lock-protected Float32 ring buffer on the UDP receive thread (zero extra queue hops).
        ringBuffer.writePCM16LE(data, sampleFrames: sampleFrames)
    }

    private func activateSessionLocked() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Full exclusive `.playback` (no `.mixWithOthers`) so iPadOS never ducks or silences game audio.
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setPreferredSampleRate(Double(OPS1.defaultAudioSampleRate))
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
        } catch {
            NSLog("[GameStreamAudioPlayer] AVAudioSession activation error: %@", error.localizedDescription)
        }
    }

    private func buildAndStartEngineLocked() {
        teardownEngineLocked()
        guard started else { return }

        let newEngine = AVAudioEngine()
        let ring = self.ringBuffer
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let count = Int(frameCount)
            guard abl.count >= 2,
                  let leftPtr = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let rightPtr = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                for buf in abl {
                    if let p = buf.mData { memset(p, 0, Int(buf.mDataByteSize)) }
                }
                return noErr
            }
            ring.read(frameCount: count, intoLeft: leftPtr, intoRight: rightPtr)
            return noErr
        }

        newEngine.attach(node)
        newEngine.connect(node, to: newEngine.mainMixerNode, format: format)
        newEngine.mainMixerNode.outputVolume = muted ? 0 : 1
        newEngine.prepare()

        do {
            try newEngine.start()
            self.engine = newEngine
            self.sourceNode = node
            self.configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: newEngine,
                queue: nil
            ) { [weak self] _ in
                self?.scheduleRebuild()
            }
        } catch {
            NSLog("[GameStreamAudioPlayer] AVAudioEngine.start() failed: %@", error.localizedDescription)
            newEngine.stop()
        }
    }

    private func teardownEngineLocked() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        engine?.stop()
        engine = nil
        sourceNode = nil
    }

    private func installRouteObserverLocked() {
        guard routeObserver == nil else { return }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            // Ignore categoryChange notifications triggered by our own setup to prevent rebuild loops.
            if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue: raw) == .categoryChange {
                return
            }
            self?.scheduleRebuild()
        }
    }

    private func scheduleRebuild() {
        queue.async { [weak self] in
            guard let self, self.started else { return }
            self.pendingRebuild?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.started else { return }
                // Rebuild engine graph cleanly WITHOUT re-invoking setCategory in a loop.
                self.buildAndStartEngineLocked()
            }
            self.pendingRebuild = work
            self.queue.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
        }
    }
}

// MARK: - Zero-Copy Hardware VideoToolbox Decoder (AVSampleBufferDisplayLayer)

/// Feeds Annex-B HEVC / H.264 access units directly into an `AVSampleBufferDisplayLayer`
/// for hardware VideoToolbox decode with zero intermediate pixel copies.
final class GameStreamVideoDecoder: @unchecked Sendable {
    let displayLayer: AVSampleBufferDisplayLayer
    private let decodeQueue = DispatchQueue(label: "org.omarchypad.gamestream.decode", qos: .userInteractive)
    private var activeCodec: OPS1.Codec?
    private var formatDesc: CMVideoFormatDescription?
    private var cachedVPS: Data?
    private var cachedSPS: Data?
    private var cachedPPS: Data?
    private var timebase: CMTimebase?
    private var pacer = GameStreamTimebasePacer()
    var onNeedsIDR: (@Sendable () -> Void)?

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
        var tb: CMTimebase?
        if CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &tb
        ) == noErr, let tb {
            CMTimebaseSetRate(tb, rate: 1.0)
            self.timebase = tb
            DispatchQueue.main.async {
                displayLayer.controlTimebase = tb
            }
        }
    }

    func reset() {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            self.activeCodec = nil
            self.formatDesc = nil
            self.cachedVPS = nil
            self.cachedSPS = nil
            self.cachedPPS = nil
            self.pacer.reset()
            let layer = self.displayLayer
            DispatchQueue.main.async {
                layer.flushAndRemoveImage()
            }
        }
    }

    func decode(_ frame: FrameReassembler.AssembledFrame) {
        decodeQueue.async { [weak self] in
            self?.decodeOnQueue(frame)
        }
    }

    private func decodeOnQueue(_ frame: FrameReassembler.AssembledFrame) {
        let parsed = AnnexBParser.parse(frame.data, codec: frame.codec, flags: frame.flags)
        guard !parsed.sampleData.isEmpty else { return }

        // Reset format description if codec switched mid-stream.
        if activeCodec != frame.codec {
            activeCodec = frame.codec
            formatDesc = nil
            cachedVPS = nil
            cachedSPS = nil
            cachedPPS = nil
        }

        // Update cached parameter sets whenever present (host prepends before every IDR).
        var paramsChanged = false
        if let vps = parsed.vps, vps != cachedVPS { cachedVPS = vps; paramsChanged = true }
        if let sps = parsed.sps, sps != cachedSPS { cachedSPS = sps; paramsChanged = true }
        if let pps = parsed.pps, pps != cachedPPS { cachedPPS = pps; paramsChanged = true }

        if formatDesc == nil || paramsChanged {
            guard let desc = buildFormatDescription(codec: frame.codec) else {
                onNeedsIDR?()
                return
            }
            formatDesc = desc
        }

        guard let formatDesc else { return }

        // Check display layer health before enqueuing; recover with flush + timebase reset + IDR request.
        if displayLayer.status == .failed || displayLayer.requiresFlushToResumeDecoding {
            displayLayer.flush()
            pacer.reset()
            onNeedsIDR?()
            if !parsed.isKeyframe { return }
        }

        // Build owned CMBlockBuffer containing the 4-byte length-prefixed HVCC/AVCC sample payload.
        let sampleLen = parsed.sampleData.count
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: sampleLen,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: sampleLen,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return }

        let copyStatus: OSStatus = parsed.sampleData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: sampleLen
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        // Pace frames cleanly against the hardware 120 Hz CMTimebase (8 ms target lead, 25 ms drift resync)
        // WITHOUT DisplayImmediately so Wi-Fi arrival jitter never causes double/skipped refreshes.
        let currentTBUS: Int64? = timebase.map { tb in
            let t = CMTimebaseGetTime(tb)
            return Int64((CMTimeGetSeconds(t) * 1_000_000.0).rounded())
        }
        let paced = pacer.evaluate(framePTSUS: frame.ptsUS, currentTimebaseUS: currentTBUS)
        if let tb = timebase, case .anchor(let anchorUS) = paced.action {
            CMTimebaseSetTime(tb, time: CMTime(value: CMTimeValue(anchorUS), timescale: 1_000_000))
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(paced.ptsUS), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = sampleLen
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sampleBuffer else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            if timebase == nil {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
            if !parsed.isKeyframe {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }

        displayLayer.enqueue(sampleBuffer)

        if displayLayer.status == .failed {
            displayLayer.flush()
            pacer.reset()
            onNeedsIDR?()
        }
    }

    private func buildFormatDescription(codec: OPS1.Codec) -> CMVideoFormatDescription? {
        switch codec {
        case .hevc:
            guard let vps = cachedVPS, let sps = cachedSPS, let pps = cachedPPS else { return nil }
            var desc: CMVideoFormatDescription?
            let status: OSStatus = vps.withUnsafeBytes { (vpsBuf: UnsafeRawBufferPointer) -> OSStatus in
                sps.withUnsafeBytes { (spsBuf: UnsafeRawBufferPointer) -> OSStatus in
                    pps.withUnsafeBytes { (ppsBuf: UnsafeRawBufferPointer) -> OSStatus in
                        guard let vp = vpsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let sp = spsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let pp = ppsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            return -1
                        }
                        var ptrs: [UnsafePointer<UInt8>] = [vp, sp, pp]
                        var sizes: [Int] = [vps.count, sps.count, pps.count]
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 3,
                            parameterSetPointers: &ptrs,
                            parameterSetSizes: &sizes,
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &desc
                        )
                    }
                }
            }
            return status == noErr ? desc : nil

        case .h264:
            guard let sps = cachedSPS, let pps = cachedPPS else { return nil }
            var desc: CMVideoFormatDescription?
            let status: OSStatus = sps.withUnsafeBytes { (spsBuf: UnsafeRawBufferPointer) -> OSStatus in
                pps.withUnsafeBytes { (ppsBuf: UnsafeRawBufferPointer) -> OSStatus in
                    guard let sp = spsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let pp = ppsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return -1
                    }
                    var ptrs: [UnsafePointer<UInt8>] = [sp, pp]
                    var sizes: [Int] = [sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 2,
                        parameterSetPointers: &ptrs,
                        parameterSetSizes: &sizes,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &desc
                    )
                }
            }
            return status == noErr ? desc : nil
        }
    }
}

// MARK: - Live Telemetry Stats & Phase

struct GameStreamStats: Equatable, Sendable {
    var rttMs: Double? = nil
    var fps: Double = 0
    var bitrateMbps: Double = 0
    var droppedFrames: UInt64 = 0
    var codec: OPS1.Codec? = nil
    var width: Int = 0
    var height: Int = 0
    var receivedPackets: UInt64 = 0
    var audioPacketsReceived: UInt64 = 0
    var hasVideoFrame: Bool = false

    var hudSummary: String {
        var parts: [String] = []
        if let codec {
            parts.append(codec.badge)
        }
        parts.append("\(Int(fps.rounded())) fps")
        if let rttMs {
            parts.append(String(format: "%.0f ms", rttMs))
        } else {
            parts.append("-- ms")
        }
        parts.append(String(format: "%.1f Mbps", bitrateMbps))
        return parts.joined(separator: " · ")
    }
}

enum GameStreamPhase: Equatable {
    case idle
    case connecting(String)
    case hostBinaryMissing(hostName: String)
    case streaming(endpoint: String)
    case error(String)
}

// MARK: - Direct UDP Transport State (Off-Main Queue)

private final class GameStreamUDPTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.omarchypad.gamestream.udp", qos: .userInteractive)
    private let decoder: GameStreamVideoDecoder
    private let audio: GameStreamAudioPlayer
    private let sessionID: UInt32
    private var connection: NWConnection?
    private var reassembler = FrameReassembler()
    private var seq: UInt32 = 0
    private var stopped = false
    private var keepaliveTimer: DispatchSourceTimer?
    private var pingTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var lastIDRRequestUS: UInt64 = 0

    // Telemetry accumulators (mutated strictly on `queue`)
    private var framesInWindow: UInt64 = 0
    private var bytesInWindow: UInt64 = 0
    private var totalPackets: UInt64 = 0
    private var totalAudioPackets: UInt64 = 0
    private var hasVideoFrame = false
    private var activeCodec: OPS1.Codec?
    private var smoothedRTTMs: Double?
    private var lastStatsTimeUS: UInt64 = 0

    var onStats: (@Sendable (GameStreamStats) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    init(sessionID: UInt32, decoder: GameStreamVideoDecoder, audio: GameStreamAudioPlayer) {
        self.sessionID = sessionID
        self.decoder = decoder
        self.audio = audio
    }

    func start(host: String, port: UInt16, width: Int, height: Int, initialCodec: OPS1.Codec) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                self.onError?("Invalid UDP port \(port)")
                return
            }
            self.activeCodec = initialCodec
            self.lastStatsTimeUS = Self.monotonicUS()

            let params = NWParameters.udp
            params.serviceClass = .interactiveVideo
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            self.connection = conn

            conn.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    self.sendHelloLocked()
                    self.sendPingLocked()
                    self.receiveLoopLocked()
                    self.startTimersLocked(width: width, height: height)
                case .failed(let error):
                    self.onError?("UDP connection failed: \(error.localizedDescription)")
                case .waiting(let error):
                    // Transient network wait; keepalive will resume once path returns.
                    _ = error
                default:
                    break
                }
            }
            conn.start(queue: self.queue)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopped = true
            self.keepaliveTimer?.cancel(); self.keepaliveTimer = nil
            self.pingTimer?.cancel(); self.pingTimer = nil
            self.statsTimer?.cancel(); self.statsTimer = nil
            self.connection?.stateUpdateHandler = nil
            self.connection?.cancel()
            self.connection = nil
            self.reassembler.reset()
        }
    }

    func requestIDR() {
        queue.async { [weak self] in
            self?.sendRequestIDRLocked()
        }
    }

    func sendKey(keycode: UInt16, pressed: Bool) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.sendLocked(.keyEvent(sessionID: self.sessionID, seq: self.nextSeqLocked(), keycode: keycode, pressed: pressed))
        }
    }

    func sendMouseRel(dx: Int16, dy: Int16, wheel: Int16, buttons: OPS1.MouseButtons) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.sendLocked(.mouseRel(sessionID: self.sessionID, seq: self.nextSeqLocked(), dx: dx, dy: dy, wheel: wheel, buttons: buttons))
        }
    }

    func sendMouseAbs(xNorm: UInt16, yNorm: UInt16, buttons: OPS1.MouseButtons) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.sendLocked(.mouseAbs(sessionID: self.sessionID, seq: self.nextSeqLocked(), xNorm: xNorm, yNorm: yNorm, buttons: buttons))
        }
    }

    func sendGamepad(_ state: OPS1.GamepadState) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.sendLocked(.gamepadState(sessionID: self.sessionID, seq: self.nextSeqLocked(), state: state))
        }
    }

    private func nextSeqLocked() -> UInt32 {
        seq &+= 1
        return seq
    }

    private func sendLocked(_ packet: OPS1.Packet) {
        guard let connection, !stopped else { return }
        let data = packet.encode()
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func sendHelloLocked() {
        sendLocked(.hello(sessionID: sessionID, seq: nextSeqLocked()))
    }

    private func sendPingLocked() {
        sendLocked(.ping(sessionID: sessionID, seq: nextSeqLocked(), clientTSUS: Self.monotonicUS()))
    }

    private func sendRequestIDRLocked() {
        let now = Self.monotonicUS()
        guard now &- lastIDRRequestUS >= 250_000 else { return }
        lastIDRRequestUS = now
        sendLocked(.requestIDR(sessionID: sessionID, seq: nextSeqLocked()))
    }

    private func startTimersLocked(width: Int, height: Int) {
        // 500 ms HELLO keepalive so host always knows client UDP addr:port.
        let keepalive = DispatchSource.makeTimerSource(queue: queue)
        keepalive.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        keepalive.setEventHandler { [weak self] in
            self?.sendHelloLocked()
        }
        keepalive.resume()
        keepaliveTimer = keepalive

        // 1000 ms PING for live RTT ms telemetry.
        let ping = DispatchSource.makeTimerSource(queue: queue)
        ping.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        ping.setEventHandler { [weak self] in
            self?.sendPingLocked()
        }
        ping.resume()
        pingTimer = ping

        // 500 ms HUD telemetry publish.
        let stats = DispatchSource.makeTimerSource(queue: queue)
        stats.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        stats.setEventHandler { [weak self] in
            guard let self, !self.stopped else { return }
            let now = Self.monotonicUS()
            let dtSec = max(0.05, Double(now &- self.lastStatsTimeUS) / 1_000_000.0)
            let fps = Double(self.framesInWindow) / dtSec
            let mbps = (Double(self.bytesInWindow) * 8.0) / (dtSec * 1_000_000.0)
            self.framesInWindow = 0
            self.bytesInWindow = 0
            self.lastStatsTimeUS = now

            let snapshot = GameStreamStats(
                rttMs: self.smoothedRTTMs,
                fps: fps,
                bitrateMbps: mbps,
                droppedFrames: UInt64(self.reassembler.totalDroppedFrames),
                codec: self.activeCodec,
                width: width,
                height: height,
                receivedPackets: self.totalPackets,
                audioPacketsReceived: self.totalAudioPackets,
                hasVideoFrame: self.hasVideoFrame
            )
            self.onStats?(snapshot)
        }
        stats.resume()
        statsTimer = stats
    }

    private func receiveLoopLocked() {
        guard let connection, !stopped else { return }
        connection.receiveMessage { [weak self] content, _, _, error in
            guard let self, !self.stopped else { return }
            if let data = content, !data.isEmpty {
                self.handleInboundLocked(data)
            }
            if error == nil {
                self.receiveLoopLocked()
            } else {
                // Transient UDP ICMP/port unreachable while host warms up; retry briefly.
                self.queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                    self?.receiveLoopLocked()
                }
            }
        }
    }

    private func handleInboundLocked(_ data: Data) {
        totalPackets += 1
        bytesInWindow += UInt64(data.count)
        guard let packet = OPS1.Packet.decode(data) else { return }

        switch packet {
        case .video(let videoPkt):
            guard videoPkt.sessionID == sessionID || sessionID == 0 else { return }
            activeCodec = videoPkt.codec
            let result = reassembler.ingest(videoPkt)
            if result.needsIDR {
                sendRequestIDRLocked()
            }
            if let frame = result.frame {
                framesInWindow += 1
                hasVideoFrame = true
                decoder.decode(frame)
            }

        case .audio(let audioPkt):
            guard audioPkt.sessionID == sessionID || sessionID == 0 else { return }
            totalAudioPackets += 1
            audio.enqueue(pcm16: audioPkt.payload, sampleFrames: Int(audioPkt.sampleFrames))

        case .pong(let sid, _, let clientTSUS):
            guard sid == sessionID || sessionID == 0 else { return }
            let now = Self.monotonicUS()
            if now >= clientTSUS {
                let sampleMs = Double(now - clientTSUS) / 1000.0
                if let prev = smoothedRTTMs {
                    smoothedRTTMs = prev * 0.7 + sampleMs * 0.3
                } else {
                    smoothedRTTMs = sampleMs
                }
            }

        default:
            break
        }
    }

    private static func monotonicUS() -> UInt64 {
        UInt64(DispatchTime.now().uptimeNanoseconds / 1_000)
    }
}

// MARK: - Per-Tile Session

/// Manages one `.gameStream` tile's SSH launch (or direct UDP), hardware decode, audio, and input.
@MainActor final class GameStreamSession: ObservableObject {
    let tileID: UUID
    @Published var request: GameStreamRequest
    @Published var phase: GameStreamPhase = .idle
    @Published var stats = GameStreamStats()
    @Published var isMuted = false
    @Published var showHUD = true
    @Published var hostName = "host"
    @Published var connectedGamepads = 0

    let displayLayer: AVSampleBufferDisplayLayer
    private let decoder: GameStreamVideoDecoder
    private let audio = GameStreamAudioPlayer()
    let gamepadMonitor = GameStreamGamepadMonitor()

    private var transport: GameStreamUDPTransport?
    private var ownedSSH: SSHClient?
    private var startTask: Task<Void, Never>?
    private var lastSize = CGSize(width: 1920, height: 1080)

    init(tileID: UUID, request: GameStreamRequest) {
        self.tileID = tileID
        self.request = request
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        self.displayLayer = layer
        self.decoder = GameStreamVideoDecoder(displayLayer: layer)

        self.decoder.onNeedsIDR = { [weak self] in
            Task { @MainActor [weak self] in
                self?.transport?.requestIDR()
            }
        }
        self.gamepadMonitor.onStateChange = { [weak self] state in
            self?.transport?.sendGamepad(state)
        }
        self.gamepadMonitor.onControllerCountChange = { [weak self] count in
            self?.connectedGamepads = count
        }
    }

    func start(using wm: WindowManager, viewportSize: CGSize) {
        startTask?.cancel()
        teardownTransport()

        let scale = Double(UIScreen.main.scale)
        let activeRes = request.resolution ?? GameStreamResolution.stored()
        request.resolution = activeRes
        let target = activeRes.targetSize(
            viewportWidth: Double(viewportSize.width),
            viewportHeight: Double(viewportSize.height),
            scale: scale
        )
        let pixelW = target.width
        let pixelH = target.height
        lastSize = CGSize(width: pixelW, height: pixelH)

        // Direct UDP path (manual host:port or benchmark mode).
        if let directHost = request.directHost?.trimmingCharacters(in: .whitespacesAndNewlines),
           !directHost.isEmpty {
            let port = request.directPort ?? OPS1.defaultPort
            let sid = request.sessionID ?? 1
            hostName = directHost
            startDirectUDP(
                host: directHost,
                port: port,
                sessionID: sid,
                width: pixelW,
                height: pixelH,
                codec: request.codec
            )
            return
        }

        // Manual custom Game Stream without a direct host or paired host: stay in `.idle` so the inline form opens.
        if request.preset == .custom && (request.customApp?.isEmpty ?? true) && !request.testPattern {
            if let host = resolveHost(in: wm) {
                hostName = host.name
            }
            phase = .idle
            return
        }

        // If multiple SSH hosts are configured and none explicitly chosen, let the user pick in the tile.
        let hosts = wm.config.hosts ?? []
        if request.host == nil && hosts.count > 1 {
            phase = .idle
            return
        }

        // SSH-launched `opad-stream-host` path.
        guard let host = resolveHost(in: wm) else {
            phase = .idle
            return
        }
        let requestedSessionID = request.sessionID ?? UInt32.random(in: 1...UInt32.max)
        request.sessionID = requestedSessionID
        hostName = host.name
        phase = .connecting("Launching \(request.name) on \(host.name)…")

        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                let ssh = try await self.acquireSSHClient(wm: wm, host: host)
                try Task.checkCancellation()

                let cmd = GameStreamLaunch.sshCommand(for: self.request, width: pixelW, height: pixelH, sessionID: requestedSessionID)
                // Stream stdout live: `opad-stream-host` prints one JSON handshake line and stays
                // in the foreground until SSH closes (sending stdin EOF so zero orphan processes remain).
                let stream = try await ssh.executeCommandStream(cmd, inShell: false)
                var stdoutBuf = ""
                var stderrBuf = ""
                var handshakeStarted = false
                var exitCode = 0

                do {
                    for try await chunk in stream {
                        try Task.checkCancellation()
                        switch chunk {
                        case .stdout(let buffer):
                            if let piece = buffer.getString(at: buffer.readerIndex, length: buffer.readableBytes) {
                                stdoutBuf.append(piece)
                                if !handshakeStarted,
                                   stdoutBuf.contains("\n"),
                                   let handshake = GameStreamLaunch.parseHandshake(from: stdoutBuf, fallbackSessionID: requestedSessionID) {
                                    handshakeStarted = true
                                    let udpHost = (handshake.hostIP?.isEmpty == false) ? handshake.hostIP! : host.hostname
                                    let activeSessionID = handshake.sessionID != 0 ? handshake.sessionID : requestedSessionID
                                    self.startDirectUDP(
                                        host: udpHost,
                                        port: handshake.port,
                                        sessionID: activeSessionID,
                                        width: handshake.width,
                                        height: handshake.height,
                                        codec: handshake.codec
                                    )
                                }
                            }
                        case .stderr(let buffer):
                            if stderrBuf.count < 16 * 1024,
                               let piece = buffer.getString(at: buffer.readerIndex, length: buffer.readableBytes) {
                                stderrBuf.append(piece)
                            }
                        }
                    }
                } catch let failure as SSHClient.CommandFailed {
                    exitCode = failure.exitCode
                }

                try Task.checkCancellation()
                if GameStreamLaunch.isMissingBinary(stdout: stdoutBuf, stderr: stderrBuf, exitCode: exitCode) {
                    self.phase = .hostBinaryMissing(hostName: host.name)
                    return
                }
                if !handshakeStarted {
                    let msg = Self.lastNonEmptyLine(stderrBuf) ?? Self.lastNonEmptyLine(stdoutBuf)
                        ?? "opad-stream-host exited with status \(exitCode)"
                    self.phase = .error(msg)
                } else if exitCode != 0 {
                    let msg = Self.lastNonEmptyLine(stderrBuf) ?? "opad-stream-host stopped (exit \(exitCode))"
                    self.teardownTransport()
                    self.phase = .error(msg)
                }
            } catch is CancellationError {
                return
            } catch {
                let text = SSHConnectionFailure.message(error, host: host.hostname) ?? error.localizedDescription
                self.phase = .error(text)
            }
        }
    }

    func connectDirect(host: String, port: UInt16, sessionID: UInt32 = 1, testPattern: Bool = false, fps: Int = 120) {
        request.directHost = host
        request.directPort = port
        request.sessionID = sessionID
        request.testPattern = testPattern
        request.fps = fps
        hostName = host
        startTask?.cancel()
        teardownTransport()
        startDirectUDP(
            host: host,
            port: port,
            sessionID: sessionID,
            width: Int(lastSize.width),
            height: Int(lastSize.height),
            codec: request.codec
        )
    }

    func launchPreset(_ preset: GameStreamPreset, onHost hostID: String? = nil, using wm: WindowManager, viewportSize: CGSize) {
        request.preset = preset
        request.name = preset.title
        if let hostID { request.host = hostID }
        request.directHost = nil
        request.directPort = nil
        request.testPattern = (preset == .testPattern)
        start(using: wm, viewportSize: viewportSize)
    }

    func toggleMute() {
        isMuted.toggle()
        audio.setMuted(isMuted)
    }

    func setBitrate(_ mbps: Int, using wm: WindowManager, viewportSize: CGSize) {
        let next = GameStreamBitrate.normalize(mbps)
        GameStreamBitrate.save(next)
        request.bitrateMbps = next
        if case .streaming = phase {
            start(using: wm, viewportSize: viewportSize)
        }
    }

    func cycleBitrate(using wm: WindowManager, viewportSize: CGSize) {
        let next = GameStreamBitrate.next(after: request.bitrateMbps)
        setBitrate(next, using: wm, viewportSize: viewportSize)
    }

    func setResolution(_ resolution: GameStreamResolution, using wm: WindowManager, viewportSize: CGSize) {
        GameStreamResolution.save(resolution)
        request.resolution = resolution
        if case .streaming = phase {
            start(using: wm, viewportSize: viewportSize)
        }
    }

    func toggleResolution(using wm: WindowManager, viewportSize: CGSize) {
        let current = request.resolution ?? GameStreamResolution.stored()
        setResolution(current.toggled(), using: wm, viewportSize: viewportSize)
    }

    func requestIDR() {
        transport?.requestIDR()
    }

    func sendKey(hidUsage: Int, pressed: Bool) -> Bool {
        guard case .streaming = phase,
              let keycode = GameStreamKeyMap.evdevCode(forHIDUsage: hidUsage) else {
            return false
        }
        transport?.sendKey(keycode: keycode, pressed: pressed)
        return true
    }

    func sendMouseRel(dx: Int16, dy: Int16, wheel: Int16, buttons: OPS1.MouseButtons) {
        guard case .streaming = phase else { return }
        transport?.sendMouseRel(dx: dx, dy: dy, wheel: wheel, buttons: buttons)
    }

    func sendMouseAbs(xNorm: UInt16, yNorm: UInt16, buttons: OPS1.MouseButtons) {
        guard case .streaming = phase else { return }
        transport?.sendMouseAbs(xNorm: xNorm, yNorm: yNorm, buttons: buttons)
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        teardownTransport()
        if let owned = ownedSSH {
            ownedSSH = nil
            Task { try? await owned.close() }
        }
        phase = .idle
    }

    private func startDirectUDP(host: String, port: UInt16, sessionID: UInt32, width: Int, height: Int, codec: OPS1.Codec) {
        decoder.reset()
        audio.setMuted(isMuted)
        audio.start()

        let udp = GameStreamUDPTransport(sessionID: sessionID, decoder: decoder, audio: audio)
        udp.onStats = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.stats = snapshot
            }
        }
        udp.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.phase = .error(message)
            }
        }
        transport = udp
        stats = GameStreamStats(codec: codec, width: width, height: height)
        phase = .streaming(endpoint: "\(host):\(port)")
        udp.start(host: host, port: port, width: width, height: height, initialCodec: codec)
        gamepadMonitor.start()
    }

    private func teardownTransport() {
        gamepadMonitor.stop()
        transport?.stop()
        transport = nil
        audio.stop()
        decoder.reset()
    }

    private func resolveHost(in wm: WindowManager) -> Host? {
        let hosts = wm.config.hosts ?? []
        if let wanted = request.host, !wanted.isEmpty {
            if let exact = hosts.first(where: { $0.id == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return exact
            }
        }
        return hosts.first
    }

    private func acquireSSHClient(wm: WindowManager, host: Host) async throws -> SSHClient {
        let workspaces = [wm.remote, wm.displays?.peer(of: wm)?.remote].compactMap { $0 }
        for space in workspaces {
            if let live = space.sessions.values.first(where: { $0.host?.id == host.id && $0.connected }),
               let client = live.sshClient {
                return client
            }
        }
        if let ownedSSH { return ownedSSH }

        let auth = try RemoteDisplaySession.authentication(for: host)
        var untrusted = false
        let validator = TrustCheck(host: host) { _, _ in untrusted = true }
        try await SSHPreflight.connect(host: host.hostname, port: host.port ?? 22)
        do {
            let client = try await SSHClient.connect(
                host: host.hostname,
                port: host.port ?? 22,
                authenticationMethod: auth,
                hostKeyValidator: .custom(validator),
                reconnect: .never,
                group: .singleton,
                connectTimeout: .seconds(20)
            )
            ownedSSH = client
            return client
        } catch {
            if untrusted {
                throw RemoteFiles.Failure("Verify SSH host key for \(host.name) in a terminal tile first")
            }
            throw error
        }
    }

    private static func lastNonEmptyLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last { !$0.isEmpty }
    }
}

// MARK: - Workspace-Scoped Coordinator

@MainActor final class GameStreamCoordinator: ObservableObject {
    weak var wm: WindowManager?
    private(set) var sessions: [UUID: GameStreamSession] = [:]

    func session(for tile: Tile) -> GameStreamSession {
        if let existing = sessions[tile.id] { return existing }
        let request = GameStreamRequest.decode(tile.address)
            ?? GameStreamRequest(name: GameStreamPreset.custom.title, preset: .custom)
        let created = GameStreamSession(tileID: tile.id, request: request)
        sessions[tile.id] = created
        return created
    }

    func reconcile(_ desk: Desktop) {
        var live = Set(desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] })
        if let pad = desk.scratchpad { live.insert(pad.tile.id) }
        if let wm, let peer = wm.displays?.peer(of: wm) {
            live.formUnion(peer.desk.spaces.flatMap { $0.root?.tiles.map(\.id) ?? [] })
            if let otherPad = peer.desk.scratchpad { live.insert(otherPad.tile.id) }
        }
        for id in Array(sessions.keys) where !live.contains(id) {
            sessions.removeValue(forKey: id)?.stop()
        }
    }

    func label(for tile: Tile) -> String {
        if let session = sessions[tile.id] {
            return session.request.name
        }
        return GameStreamRequest.decode(tile.address)?.name ?? "Game Stream"
    }

    func hostLabel(for tile: Tile) -> String {
        if let session = sessions[tile.id] {
            if case .streaming = session.phase {
                return "\(session.hostName) · \(session.stats.hudSummary)"
            }
            return session.hostName
        }
        if let wanted = GameStreamRequest.decode(tile.address)?.directHost, !wanted.isEmpty {
            return wanted
        }
        if let wanted = GameStreamRequest.decode(tile.address)?.host, !wanted.isEmpty {
            return wanted
        }
        return wm?.config.hosts?.first?.name ?? "opad-stream"
    }

    func deliverKey(tileID: UUID, hidUsage: Int, pressed: Bool) -> Bool {
        guard let session = sessions[tileID] else { return false }
        return session.sendKey(hidUsage: hidUsage, pressed: pressed)
    }

    func reconnect(tileID: UUID) {
        guard let wm, let session = sessions[tileID] else { return }
        session.start(using: wm, viewportSize: CGSize(width: 1920, height: 1080))
    }
}
