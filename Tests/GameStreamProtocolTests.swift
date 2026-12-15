import XCTest

final class GameStreamProtocolTests: XCTestCase {

    // MARK: - OPS1 Binary Wire Protocol Round-Trips & Exact Byte Layout

    func testVideoHEVCAndH264PacketRoundTripAndExactBytes() throws {
        let payload = Data([0x00, 0x00, 0x00, 0x01, 0x26, 0x01, 0xAA, 0xBB])
        let video = OPS1.VideoPacket(
            codec: .hevc,
            flags: [.keyframe, .config],
            pktIdx: 2,
            pktCount: 5,
            sessionID: 0x11223344,
            frameID: 0x0000010A,
            ptsUS: 0x0001_0203_0405_0607,
            payload: payload
        )
        let encoded = OPS1.Packet.video(video).encode()
        XCTAssertEqual(encoded.count, OPS1.videoHeaderSize + payload.count)
        // Exact big-endian wire header layout
        XCTAssertEqual(Array(encoded[0..<4]), [0x4F, 0x50, 0x53, 0x31]) // "OPS1"
        XCTAssertEqual(encoded[4], 0x01)                                // HEVC
        XCTAssertEqual(encoded[5], 0x03)                                // KEYFRAME | CONFIG
        XCTAssertEqual(Array(encoded[6..<8]), [0x00, 0x02])             // pkt_idx
        XCTAssertEqual(Array(encoded[8..<10]), [0x00, 0x05])            // pkt_count
        XCTAssertEqual(Array(encoded[10..<12]), [0x00, 0x00])           // reserved
        XCTAssertEqual(Array(encoded[12..<16]), [0x11, 0x22, 0x33, 0x44])
        XCTAssertEqual(Array(encoded[16..<20]), [0x00, 0x00, 0x01, 0x0A])
        XCTAssertEqual(Array(encoded[20..<28]), [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07])

        let decoded = try XCTUnwrap(OPS1.Packet.decode(encoded))
        XCTAssertEqual(decoded, .video(video))

        // H.264 variant (kind = 0x02)
        var h264 = video
        h264.codec = .h264
        h264.flags = []
        let h264Data = OPS1.Packet.video(h264).encode()
        XCTAssertEqual(h264Data[4], 0x02)
        XCTAssertEqual(OPS1.Packet.decode(h264Data), .video(h264))
    }

    func testAudioPCM16PacketRoundTrip() throws {
        let pcm = Data((0..<960).map { UInt8($0 & 0xFF) })
        let audio = OPS1.AudioPacket(
            flags: 0,
            sampleFrames: 240,
            sessionID: 42,
            seq: 9001,
            ptsUS: 12_345_678,
            payload: pcm
        )
        let data = OPS1.Packet.audio(audio).encode()
        XCTAssertEqual(data.count, OPS1.audioHeaderSize + 960)
        XCTAssertEqual(data[4], 0x10)
        XCTAssertEqual(Array(data[6..<8]), [0x00, 0xF0]) // 240 big-endian
        XCTAssertEqual(OPS1.Packet.decode(data), .audio(audio))
    }

    func testControlAndInputPacketRoundTrips() throws {
        let packets: [(OPS1.Packet, Int, UInt8)] = [
            (.hello(sessionID: 7, seq: 1), 16, 0x20),
            (.requestIDR(sessionID: 7, seq: 2), 16, 0x21),
            (.ping(sessionID: 7, seq: 3, clientTSUS: 987_654_321), 24, 0x22),
            (.pong(sessionID: 7, seq: 3, clientTSUS: 987_654_321), 24, 0x23),
            (.keyEvent(sessionID: 7, seq: 4, keycode: 30, pressed: true), 19, 0x30),
            (.keyEvent(sessionID: 7, seq: 5, keycode: 30, pressed: false), 19, 0x30),
            (.mouseRel(sessionID: 7, seq: 6, dx: -120, dy: 45, wheel: -3, buttons: [.left, .right]), 23, 0x31),
            (.mouseAbs(sessionID: 7, seq: 7, xNorm: 32768, yNorm: 65535, buttons: [.middle]), 21, 0x32),
            (.gamepadState(
                sessionID: 7,
                seq: 8,
                state: OPS1.GamepadState(
                    buttons: [.a, .b, .x, .y, .lb, .rb, .back, .start, .guide, .ls, .rs, .up, .down, .left, .right],
                    lt: 200,
                    rt: 255,
                    lx: -32767,
                    ly: 16384,
                    rx: 32767,
                    ry: -1024
                )
            ), 28, 0x33)
        ]

        for (pkt, expectedSize, expectedKind) in packets {
            let encoded = pkt.encode()
            XCTAssertEqual(encoded.count, expectedSize, "size mismatch for kind 0x\(String(expectedKind, radix: 16))")
            XCTAssertEqual(encoded[4], expectedKind)
            let decoded = try XCTUnwrap(OPS1.Packet.decode(encoded))
            XCTAssertEqual(decoded, pkt)
        }
    }

    func testGamepadButtonBitPositionsMatchSpec() {
        let state = OPS1.GamepadState(
            buttons: [.a, .start, .right], // bits 0, 7, 14 -> 0x4081
            lt: 128,
            rt: 64,
            lx: -1,
            ly: 2,
            rx: -3,
            ry: 4
        )
        let data = OPS1.Packet.gamepadState(sessionID: 1, seq: 1, state: state).encode()
        XCTAssertEqual(Array(data[16..<18]), [0x40, 0x81])
        XCTAssertEqual(data[18], 128)
        XCTAssertEqual(data[19], 64)
        XCTAssertEqual(Array(data[20..<22]), [0xFF, 0xFF]) // -1 BE
        XCTAssertEqual(Array(data[22..<24]), [0x00, 0x02]) // +2 BE
        XCTAssertEqual(Array(data[24..<26]), [0xFF, 0xFD]) // -3 BE
        XCTAssertEqual(Array(data[26..<28]), [0x00, 0x04]) // +4 BE
    }

    func testMalformedPacketsRejected() {
        XCTAssertNil(OPS1.Packet.decode(Data()))
        XCTAssertNil(OPS1.Packet.decode(Data("BAD1000000000000".utf8)))
        // Truncated video header
        var shortVideo = Data([0x4F, 0x50, 0x53, 0x31, 0x01])
        shortVideo.append(contentsOf: [UInt8](repeating: 0, count: 10))
        XCTAssertNil(OPS1.Packet.decode(shortVideo))
        // Unknown kind
        var unknown = Data([0x4F, 0x50, 0x53, 0x31, 0x99])
        unknown.append(contentsOf: [UInt8](repeating: 0, count: 16))
        XCTAssertNil(OPS1.Packet.decode(unknown))
    }

    // MARK: - FrameReassembler (Out-of-Order + Packet Loss -> IDR Recovery)

    func testFrameReassemblerOutOfOrderAndDuplicateTolerance() throws {
        var reassembler = OPSFrameReassembler()
        func pkt(_ idx: UInt16, _ bytes: [UInt8]) -> OPS1.VideoPacket {
            OPS1.VideoPacket(
                codec: .hevc,
                flags: [.keyframe, .config],
                pktIdx: idx,
                pktCount: 3,
                sessionID: 10,
                frameID: 1,
                ptsUS: 1000,
                payload: Data(bytes)
            )
        }

        // Arrive out-of-order: 2, 0, duplicate 0, then 1 completes the frame.
        XCTAssertNil(reassembler.ingest(pkt(2, [5, 6])).frame)
        XCTAssertNil(reassembler.ingest(pkt(0, [1, 2])).frame)
        XCTAssertNil(reassembler.ingest(pkt(0, [1, 2])).frame) // duplicate ignored cleanly
        let final = reassembler.ingest(pkt(1, [3, 4]))
        XCTAssertFalse(final.needsIDR)
        let frame = try XCTUnwrap(final.frame)
        XCTAssertEqual(frame.frameID, 1)
        XCTAssertEqual(frame.data, Data([1, 2, 3, 4, 5, 6]))
        XCTAssertEqual(reassembler.totalDroppedFrames, 0)
    }

    func testFrameReassemblerPacketLossTriggersIDRAndRecoversOnKeyframe() throws {
        var reassembler = FrameReassembler()
        // Frame 1: complete keyframe
        let f1 = reassembler.ingest(OPS1.VideoPacket(
            codec: .hevc, flags: [.keyframe], pktIdx: 0, pktCount: 1,
            sessionID: 1, frameID: 1, ptsUS: 1000, payload: Data([0xAA])
        ))
        XCTAssertNotNil(f1.frame)
        XCTAssertFalse(f1.needsIDR)

        // Frame 2 is lost completely; Frame 3 (P-frame) arrives -> gap triggers needsIDR & droppedFrames == 1.
        let f3 = reassembler.ingest(OPS1.VideoPacket(
            codec: .hevc, flags: [], pktIdx: 0, pktCount: 1,
            sessionID: 1, frameID: 3, ptsUS: 3000, payload: Data([0xBB])
        ))
        XCTAssertNil(f3.frame)
        XCTAssertTrue(f3.needsIDR)
        XCTAssertGreaterThanOrEqual(reassembler.totalDroppedFrames, 1)

        // Frame 4 (IDR keyframe) arrives -> recovers cleanly and emits frame!
        let f4 = reassembler.ingest(OPS1.VideoPacket(
            codec: .hevc, flags: [.keyframe, .config], pktIdx: 0, pktCount: 1,
            sessionID: 1, frameID: 4, ptsUS: 4000, payload: Data([0xCC])
        ))
        XCTAssertFalse(f4.needsIDR)
        let recovered = try XCTUnwrap(f4.frame)
        XCTAssertEqual(recovered.frameID, 4)
        XCTAssertEqual(recovered.data, Data([0xCC]))
    }

    // MARK: - Annex-B -> HVCC / AVCC Conversion

    func testAnnexBHEVCExtractsVPSSPSPPSAndBuildsHVCC() {
        // HEVC NAL types: VPS=32 (0x40 0x01), SPS=33 (0x42 0x01), PPS=34 (0x44 0x01), IDR_W_RADL=19 (0x26 0x01)
        let vps = Data([0x40, 0x01, 0x0C, 0x01])
        let sps = Data([0x42, 0x01, 0x01, 0x60, 0x00])
        let pps = Data([0x44, 0x01, 0xC1, 0x72])
        let idr = Data([0x26, 0x01, 0xAF, 0xDE, 0xAD, 0xBE, 0xEF])

        var annexB = Data()
        annexB.append(contentsOf: [0x00, 0x00, 0x00, 0x01]); annexB.append(vps) // 4-byte start code
        annexB.append(contentsOf: [0x00, 0x00, 0x01]); annexB.append(sps)       // 3-byte start code
        annexB.append(contentsOf: [0x00, 0x00, 0x00, 0x01]); annexB.append(pps)
        annexB.append(contentsOf: [0x00, 0x00, 0x01]); annexB.append(idr)

        let parsed = AnnexBParser.parse(annexB, codec: .hevc)
        XCTAssertEqual(parsed.vps, vps)
        XCTAssertEqual(parsed.sps, sps)
        XCTAssertEqual(parsed.pps, pps)
        XCTAssertTrue(parsed.isKeyframe)
        // HVCC sampleData = 4-byte BE length (7) + idr bytes
        XCTAssertEqual(parsed.sampleData, Data([0x00, 0x00, 0x00, 0x07]) + idr)
    }

    func testAnnexBH264ExtractsSPSPPSAndBuildsAVCC() {
        // H.264 NAL types: SPS=7 (0x67), PPS=8 (0x68), IDR=5 (0x65), non-IDR=1 (0x41)
        let sps = Data([0x67, 0x64, 0x00, 0x28])
        let pps = Data([0x68, 0xEE, 0x3C, 0x80])
        let idr = Data([0x65, 0x88, 0x84, 0x21])

        var annexB = Data()
        annexB.append(contentsOf: [0x00, 0x00, 0x00, 0x01]); annexB.append(sps)
        annexB.append(contentsOf: [0x00, 0x00, 0x01]); annexB.append(pps)
        annexB.append(contentsOf: [0x00, 0x00, 0x00, 0x01]); annexB.append(idr)

        let parsed = AnnexBParser.parse(annexB, codec: .h264)
        XCTAssertNil(parsed.vps)
        XCTAssertEqual(parsed.sps, sps)
        XCTAssertEqual(parsed.pps, pps)
        XCTAssertTrue(parsed.isKeyframe)
        XCTAssertEqual(parsed.sampleData, Data([0x00, 0x00, 0x00, 0x04]) + idr)

        // Non-IDR P-slice
        let pSlice = Data([0x00, 0x00, 0x00, 0x01, 0x41, 0x9A, 0x22])
        let parsedP = AnnexBParser.parse(pSlice, codec: .h264)
        XCTAssertFalse(parsedP.isKeyframe)
        XCTAssertEqual(parsedP.sampleData, Data([0x00, 0x00, 0x00, 0x03, 0x41, 0x9A, 0x22]))
    }

    // MARK: - USB HID -> Linux evdev Keycode Mapping

    func testHIDToEvdevMappings() {
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x04), 30)  // A -> KEY_A
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x1A), 17)  // W -> KEY_W
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x16), 31)  // S -> KEY_S
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x07), 32)  // D -> KEY_D
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x28), 28)  // Return -> KEY_ENTER
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x29), 1)   // Escape -> KEY_ESC
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x2C), 57)  // Space -> KEY_SPACE
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x52), 103) // Up -> KEY_UP
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x51), 108) // Down -> KEY_DOWN
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x50), 105) // Left -> KEY_LEFT
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x4F), 106) // Right -> KEY_RIGHT
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0x3A), 59)  // F1 -> KEY_F1
        XCTAssertEqual(GameStreamKeyMap.evdevCode(forHIDUsage: 0xE1), 42)  // LShift -> KEY_LEFTSHIFT
        XCTAssertNil(GameStreamKeyMap.evdevCode(forHIDUsage: 0xFFFF))
    }

    // MARK: - SSH Launch Command, Handshake Parsing & Shell Integration

    func testSSHLaunchCommandAndHandshakeParsing() throws {
        let steamReq = GameStreamRequest(name: "Steam (120Hz)", preset: .steam, fps: 120, codec: .hevc)
        XCTAssertEqual(steamReq.bitrateMbps, 50)
        let cmd = GameStreamLaunch.sshCommand(for: steamReq, width: 2561, height: 1441, sessionID: 123456)
        XCTAssertTrue(cmd.contains("opad-stream-host"))
        XCTAssertTrue(cmd.contains("--app 'steam'"))
        XCTAssertTrue(cmd.contains("--fps 120"))
        XCTAssertTrue(cmd.contains("--bitrate 50"))
        XCTAssertTrue(cmd.contains("--session-id 123456"))
        XCTAssertTrue(cmd.contains("--width 2560"))  // rounded even
        XCTAssertTrue(cmd.contains("--height 1440")) // rounded even
        XCTAssertTrue(cmd.contains("--codec hevc"))

        XCTAssertTrue(cmd.contains("PATH=\"$HOME/.local/bin:$PATH\""))
        XCTAssertTrue(cmd.contains("--port 8495"))

        let testReq = GameStreamRequest(name: "Test Pattern", preset: .testPattern, fps: 120, codec: .h264, testPattern: true)
        let testCmd = GameStreamLaunch.sshCommand(for: testReq, width: 1920, height: 1200, sessionID: 4242)
        XCTAssertTrue(testCmd.contains("--app 'test-pattern'"))
        XCTAssertTrue(testCmd.contains("--session-id 4242"))
        XCTAssertTrue(testCmd.contains("--codec h264"))

        // Exact `opad-stream-host` handshake (`ready: true`, omits `session_id` -> falls back to requested ID)
        let hostStdout = """
        {"ready":true,"port":8495,"codec":"hevc","width":1920,"height":1200,"fps":120,"audio":true}
        """
        let hostHS = try XCTUnwrap(GameStreamLaunch.parseHandshake(from: hostStdout, fallbackSessionID: 123456))
        XCTAssertTrue(hostHS.ok)
        XCTAssertEqual(hostHS.port, 8495)
        XCTAssertEqual(hostHS.sessionID, 123456)
        XCTAssertEqual(hostHS.codec, .hevc)
        XCTAssertEqual(hostHS.width, 1920)
        XCTAssertEqual(hostHS.height, 1200)
        XCTAssertEqual(hostHS.fps, 120)
        XCTAssertEqual(hostHS.audioHz, 48000)
        XCTAssertNil(hostHS.hostIP)

        // Handshake with noisy MOTD prefix and synthetic RFC-6598 Tailscale test IP
        let stdout = """
        Welcome to Linux!
        {"ok":true,"port":8495,"session_id":778899,"codec":"hevc","width":1920,"height":1080,"fps":120,"audio_hz":48000,"host_ip":"100.64.0.42"}
        """
        let hs = try XCTUnwrap(GameStreamLaunch.parseHandshake(from: stdout))
        XCTAssertTrue(hs.ok)
        XCTAssertEqual(hs.port, 8495)
        XCTAssertEqual(hs.sessionID, 778899)
        XCTAssertEqual(hs.codec, .hevc)
        XCTAssertEqual(hs.width, 1920)
        XCTAssertEqual(hs.height, 1080)
        XCTAssertEqual(hs.fps, 120)
        XCTAssertEqual(hs.audioHz, 48000)
        XCTAssertEqual(hs.hostIP, "100.64.0.42")

        XCTAssertNil(GameStreamLaunch.parseHandshake(from: "not json at all"))
        XCTAssertTrue(GameStreamLaunch.isMissingBinary(stdout: "", stderr: "bash: opad-stream-host: command not found", exitCode: 127))
        XCTAssertTrue(GameStreamLaunch.isMissingBinary(stdout: "{\"ok\":false,\"error\":\"opad-stream-host_missing\"}", stderr: "", exitCode: 127))
        XCTAssertFalse(GameStreamLaunch.isMissingBinary(stdout: "{}", stderr: "bind failed", exitCode: 1))
    }

    func testGameStreamRequestRoundTripAndShellTileProperties() throws {
        let req = GameStreamRequest(
            name: "Heroic (120Hz)",
            host: "gaming-box",
            preset: .heroic,
            directHost: "192.168.1.25",
            directPort: 8495,
            sessionID: 42,
            fps: 120,
            bitrateMbps: 35,
            codec: .hevc,
            testPattern: false
        )
        let decoded = try XCTUnwrap(GameStreamRequest.decode(req.encoded()))
        XCTAssertEqual(decoded, req)

        XCTAssertEqual(TileKind.gameStream.rawValue, "game-stream")
        XCTAssertEqual(WindowOpacityMode.glassy.opacity(for: .gameStream, focused: false), 1)
        XCTAssertEqual(DockGlyph.glyph(.gameStream), BarGlyph.g(0xF0EB5))
        XCTAssertEqual(AppIconResolver.known(app: "Steam (120Hz)"), .glyph(BarGlyph.g(0xF04D3)))
        XCTAssertEqual(AppIconResolver.known(app: "Heroic (120Hz)"), .glyph(BarGlyph.g(0xF04E5)))
        XCTAssertEqual(AppIconResolver.known(app: "Remote Desktop (120Hz)"), .glyph(BarGlyph.g(0xF0379)))
        XCTAssertEqual(AppIconResolver.known(app: "Stream Test Pattern (120Hz)"), .glyph(BarGlyph.g(0xF0EB5)))
    }

    func testPCM16InterleavedToFloat32DeinterleavingAccuracy() {
        let samples: [Int16] = [-32768, 32767, 0, 16384, -16384, 0]
        var pcm = Data(capacity: samples.count * 2)
        for s in samples {
            var le = s.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }

        let (left, right) = GameStreamAudioConverter.deinterleavePCM16LE(pcm, sampleFrames: 3)
        XCTAssertEqual(left.count, 3)
        XCTAssertEqual(right.count, 3)
        XCTAssertEqual(left[0], -1.0, accuracy: 1e-6)
        XCTAssertEqual(right[0], 32767.0 / 32768.0, accuracy: 1e-6)
        XCTAssertEqual(left[1], 0.0, accuracy: 1e-6)
        XCTAssertEqual(right[1], 0.5, accuracy: 1e-6)
        XCTAssertEqual(left[2], -0.5, accuracy: 1e-6)
        XCTAssertEqual(right[2], 0.0, accuracy: 1e-6)

        let short = GameStreamAudioConverter.deinterleavePCM16LE(Data([0x00, 0x01]), sampleFrames: 2)
        XCTAssertTrue(short.left.isEmpty)
        XCTAssertTrue(short.right.isEmpty)
    }

    func testCloudGamingPWAShimOriginMatchingAndDesktopUA() {
        XCTAssertTrue(CloudGamingPWAShim.matches(url: URL(string: "https://play.geforcenow.com/mall/#/")!))
        XCTAssertTrue(CloudGamingPWAShim.matches(url: URL(string: "https://www.xbox.com/play")!))
        XCTAssertTrue(CloudGamingPWAShim.matches(url: URL(string: "https://www.xbox.com/en-US/play/games/halo")!))
        XCTAssertTrue(CloudGamingPWAShim.matches(url: URL(string: "https://xbox.com/play")!))
        XCTAssertTrue(CloudGamingPWAShim.matches(url: URL(string: "https://play.xbox.com/")!))
        XCTAssertTrue(CloudGamingPWAShim.matches(url: URL(string: "https://play.xbox.com/en-US/games/bioshock")!))

        XCTAssertFalse(CloudGamingPWAShim.matches(url: URL(string: "https://www.xbox.com/en-US/consoles")!))
        XCTAssertFalse(CloudGamingPWAShim.matches(url: URL(string: "https://play.geforcenow.com.evil.example/")!))
        XCTAssertFalse(CloudGamingPWAShim.matches(url: URL(string: "https://youtube.com/watch?v=1")!))
        XCTAssertFalse(CloudGamingPWAShim.matches(url: nil))

        XCTAssertTrue(WebLayoutPolicy.needsDesktopUA(host: "play.geforcenow.com"))
        XCTAssertTrue(WebLayoutPolicy.needsDesktopUA(host: "www.xbox.com"))
        XCTAssertTrue(CloudGamingPWAShim.script.contains("navigator, 'standalone'"))
        XCTAssertTrue(CloudGamingPWAShim.script.contains("display-mode"))
    }

    func testGamepadYAxisInvertedForLinuxEvdev() {
        // X-axis keeps standard sign (-1 left -> -32767, +1 right -> +32767)
        XCTAssertEqual(GameStreamAxisMap.quantizeX(-1.0), -32767)
        XCTAssertEqual(GameStreamAxisMap.quantizeX(0.0), 0)
        XCTAssertEqual(GameStreamAxisMap.quantizeX(1.0), 32767)

        // Y-axis is negated for Linux evdev ABS_Y/ABS_RY (Apple +1.0 UP -> -32767, Apple -1.0 DOWN -> +32767)
        XCTAssertEqual(GameStreamAxisMap.quantizeY(1.0), -32767)
        XCTAssertEqual(GameStreamAxisMap.quantizeY(0.0), 0)
        XCTAssertEqual(GameStreamAxisMap.quantizeY(-1.0), 32767)

        // Triggers clamp cleanly to 0...255
        XCTAssertEqual(GameStreamAxisMap.quantizeTrigger(-0.2), 0)
        XCTAssertEqual(GameStreamAxisMap.quantizeTrigger(0.5), 128)
        XCTAssertEqual(GameStreamAxisMap.quantizeTrigger(1.5), 255)
    }

    func testPCMFloatRingBufferPrefillReadOverflowAndUnderrun() {
        func makePCM(frames: Int, leftVal: Int16, rightVal: Int16) -> Data {
            var d = Data(capacity: frames * 4)
            var leL = leftVal.littleEndian
            var leR = rightVal.littleEndian
            for _ in 0..<frames {
                withUnsafeBytes(of: &leL) { d.append(contentsOf: $0) }
                withUnsafeBytes(of: &leR) { d.append(contentsOf: $0) }
            }
            return d
        }

        let ring = PCMFloatRingBuffer(capacity: 2048, prefillFrames: 480, maxBufferedFrames: 960)
        var outL = [Float](repeating: 9.0, count: 240)
        var outR = [Float](repeating: 9.0, count: 240)

        // Below prefill threshold (240 < 480): outputs silence cleanly without consuming samples
        ring.writePCM16LE(makePCM(frames: 240, leftVal: 16384, rightVal: -16384), sampleFrames: 240)
        let n0 = ring.read(frameCount: 240, intoLeft: &outL, intoRight: &outR)
        XCTAssertEqual(n0, 0)
        XCTAssertEqual(outL[0], 0.0, accuracy: 1e-6)
        XCTAssertEqual(outR[0], 0.0, accuracy: 1e-6)
        XCTAssertEqual(ring.bufferedFrames, 240)

        // Second packet hits prefill (480 >= 480): now reads exact Float32 L/R values!
        ring.writePCM16LE(makePCM(frames: 240, leftVal: 16384, rightVal: -16384), sampleFrames: 240)
        let n1 = ring.read(frameCount: 240, intoLeft: &outL, intoRight: &outR)
        XCTAssertEqual(n1, 240)
        XCTAssertEqual(outL[0], 0.5, accuracy: 1e-6)
        XCTAssertEqual(outR[0], -0.5, accuracy: 1e-6)
        XCTAssertEqual(ring.bufferedFrames, 240)

        // Overflow trim: writing 1200 frames caps total buffered frames at maxBufferedFrames (960)
        ring.writePCM16LE(makePCM(frames: 1200, leftVal: 32767, rightVal: -32768), sampleFrames: 1200)
        XCTAssertEqual(ring.bufferedFrames, 960)

        // Drain + partial underrun zero-fills the tail cleanly
        var bigL = [Float](repeating: 9.0, count: 1000)
        var bigR = [Float](repeating: 9.0, count: 1000)
        let n2 = ring.read(frameCount: 1000, intoLeft: &bigL, intoRight: &bigR)
        XCTAssertEqual(n2, 960)
        XCTAssertEqual(bigL[0], 32767.0 / 32768.0, accuracy: 1e-6)
        XCTAssertEqual(bigR[0], -1.0, accuracy: 1e-6)
        XCTAssertEqual(bigL[960], 0.0, accuracy: 1e-6)
        XCTAssertEqual(bigR[999], 0.0, accuracy: 1e-6)
        XCTAssertEqual(ring.bufferedFrames, 0)

        // Mute forces silence cleanly
        ring.writePCM16LE(makePCM(frames: 480, leftVal: 16384, rightVal: 16384), sampleFrames: 480)
        ring.setMuted(true)
        let n3 = ring.read(frameCount: 240, intoLeft: &outL, intoRight: &outR)
        XCTAssertEqual(n3, 0)
        XCTAssertEqual(outL[0], 0.0, accuracy: 1e-6)
    }

    func testBitrateTierCyclingAndSSHDefault50Mbps() {
        XCTAssertEqual(GameStreamBitrate.defaultMbps, 50)
        XCTAssertEqual(GameStreamBitrate.tiers, [25, 50, 80])
        XCTAssertEqual(GameStreamBitrate.next(after: 25), 50)
        XCTAssertEqual(GameStreamBitrate.next(after: 50), 80)
        XCTAssertEqual(GameStreamBitrate.next(after: 80), 25)
        XCTAssertEqual(GameStreamBitrate.normalize(0), 50)
        XCTAssertEqual(GameStreamBitrate.normalize(90), 80)
        XCTAssertEqual(GameStreamBitrate.label(for: 50), "50M")
        XCTAssertEqual(GameStreamBitrate.label(for: 80), "80M")

        let highReq = GameStreamRequest(name: "Steam (120Hz)", preset: .steam, fps: 120, bitrateMbps: 80, codec: .hevc)
        let highCmd = GameStreamLaunch.sshCommand(for: highReq, width: 1920, height: 1200, sessionID: 99)
        XCTAssertTrue(highCmd.contains("--bitrate 80"))
    }

    func testResolutionCapPreservesAspectAndTogglesCleanly() {
        XCTAssertEqual(GameStreamResolution.defaultResolution, .r1200p)
        XCTAssertEqual(GameStreamResolution.r1200p.toggled(), .r1600p)
        XCTAssertEqual(GameStreamResolution.r1600p.toggled(), .r1200p)

        // 16:10 viewport scaled @ 2x -> 1200p caps at 1920x1200, 1600p allows 2560x1600
        let s1200 = GameStreamResolution.r1200p.targetSize(viewportWidth: 1280, viewportHeight: 800, scale: 2.0)
        XCTAssertEqual(s1200.width, 1920)
        XCTAssertEqual(s1200.height, 1200)
        XCTAssertEqual(s1200.width % 2, 0)
        XCTAssertEqual(s1200.height % 2, 0)

        let s1600 = GameStreamResolution.r1600p.targetSize(viewportWidth: 1280, viewportHeight: 800, scale: 2.0)
        XCTAssertEqual(s1600.width, 2560)
        XCTAssertEqual(s1600.height, 1600)

        // iPad Pro 4:3 landscape viewport (1376x1032 @ 2x) -> 1200p preserves 4:3 as 1600x1200
        let ipad1200 = GameStreamResolution.r1200p.targetSize(viewportWidth: 1376, viewportHeight: 1032, scale: 2.0)
        XCTAssertEqual(ipad1200.height, 1200)
        XCTAssertEqual(ipad1200.width, 1600)
    }

    func testTimebasePacerAnchorsKeepsSmoothAndResyncsOnDrift() {
        var pacer = GameStreamTimebasePacer()

        // First frame anchors timebase 8 ms behind PTS=0
        let first = pacer.evaluate(framePTSUS: 1_000_000, currentTimebaseUS: 0)
        XCTAssertEqual(first.ptsUS, 0)
        XCTAssertEqual(first.action, .anchor(timebaseUS: -8_000))

        // Normal 120 Hz frame (+8333 us) with slight ±4 ms Wi-Fi arrival jitter -> .keep (no re-anchor!)
        let f2 = pacer.evaluate(framePTSUS: 1_008_333, currentTimebaseUS: 4_000)
        XCTAssertEqual(f2.ptsUS, 8_333)
        XCTAssertEqual(f2.action, .keep)

        // Large drift (> 25 ms behind after Wi-Fi stall) -> cleanly re-anchors to pts - 8 ms
        let f3 = pacer.evaluate(framePTSUS: 1_050_000, currentTimebaseUS: 5_000)
        XCTAssertEqual(f3.ptsUS, 50_000)
        XCTAssertEqual(f3.action, .anchor(timebaseUS: 42_000))

        // Reset clears anchor so next frame re-anchors cleanly
        pacer.reset()
        let afterReset = pacer.evaluate(framePTSUS: 2_000_000, currentTimebaseUS: 99_999)
        XCTAssertEqual(afterReset.ptsUS, 0)
        XCTAssertEqual(afterReset.action, .anchor(timebaseUS: -8_000))
    }

    func testPCMFloatRingBufferReadTryLockNeverBlocksUnderContention() {
        let ring = PCMFloatRingBuffer(capacity: 1024, prefillFrames: 4, maxBufferedFrames: 512)
        var pcm = Data(capacity: 16 * 4)
        for _ in 0..<16 {
            var sample: Int16 = 16384
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
        }
        ring.writePCM16LE(pcm, sampleFrames: 16)

        var left = [Float](repeating: 0.75, count: 8)
        var right = [Float](repeating: -0.75, count: 8)

        // Hold the internal lock on the current thread; if `read` used blocking `os_unfair_lock_lock`,
        // calling it here would deadlock immediately. With `trylock`, it returns 0 and writes silence!
        var readCount = -1
        ring.withLockHeldForTesting {
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    readCount = ring.read(frameCount: 8, intoLeft: lBuf.baseAddress!, intoRight: rBuf.baseAddress!)
                }
            }
        }
        XCTAssertEqual(readCount, 0)
        XCTAssertTrue(left.allSatisfy { $0 == 0 }, "Contended real-time audio pull must output silence on left channel")
        XCTAssertTrue(right.allSatisfy { $0 == 0 }, "Contended real-time audio pull must output silence on right channel")

        // Once lock is released, buffered audio pulls cleanly.
        let uncontended = left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                ring.read(frameCount: 8, intoLeft: lBuf.baseAddress!, intoRight: rBuf.baseAddress!)
            }
        }
        XCTAssertEqual(uncontended, 8)
        XCTAssertGreaterThan(left[0], 0.4)
    }
}
