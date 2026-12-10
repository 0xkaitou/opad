import CoreGraphics
import ImageIO
import XCTest

/// cap: an image paste gives a hung host 15 s, then frees the queue; a picture over 20 MB is scaled down to fit
/// instead of refused.
final class CapFixTests: XCTestCase {
    func testTheDeadlineReturnsAQuickAnswer() async throws {
        let value = try await RemoteClipImage.deadline(1) { 42 }
        XCTAssertEqual(value, 42)
    }

    func testTheDeadlineGivesUpOnAnOperationThatIgnoresCancellation() async {
        let start = Date()
        do {
            _ = try await RemoteClipImage.deadline(0.2) { () async -> Int in
                let end = Date().addingTimeInterval(1.5)
                while Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
                return 1
            }
            XCTFail("no timeout")
        } catch {
            XCTAssertTrue(error is RemoteClipImage.TimedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testTheDeadlinePassesErrorsThrough() async {
        struct Boom: Error {}
        do {
            _ = try await RemoteClipImage.deadline(1) { () async throws -> Int in throw Boom() }
            XCTFail("no error")
        } catch {
            XCTAssertTrue(error is Boom)
        }
    }

    private func noisePNG(width: Int, height: Int) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let buffer = try XCTUnwrap(ctx.data).bindMemory(to: UInt32.self, capacity: ctx.bytesPerRow / 4 * height)
        var seed: UInt32 = 2463534242
        for i in 0..<(ctx.bytesPerRow / 4 * height) {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            buffer[i] = seed | 0xFF00_0000
        }
        let image = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func size(_ png: Data) throws -> (Int, Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (try XCTUnwrap(props[kCGImagePropertyPixelWidth] as? Int), try XCTUnwrap(props[kCGImagePropertyPixelHeight] as? Int))
    }

    func testAnImageOverTheLimitIsScaledDownToFitKeepingItsShape() throws {
        let png = try noisePNG(width: 800, height: 400)
        let limit = png.count / 5
        let fitted = try XCTUnwrap(RemoteClipImage.fitting(png, maxBytes: limit))
        XCTAssertLessThanOrEqual(fitted.count, limit)
        XCTAssertTrue(fitted.starts(with: [0x89, 0x50, 0x4E, 0x47]), "still PNG")
        let (w, h) = try size(fitted)
        XCTAssertLessThan(w, 800)
        XCTAssertEqual(Double(w) / Double(h), 2, accuracy: 0.02, "proportional")
        XCTAssertGreaterThan(w, 200, "scaled to fit, not to a thumbnail")
    }

    func testAnImageUnderTheLimitIsLeftAlone() throws {
        let png = try noisePNG(width: 40, height: 30)
        XCTAssertEqual(RemoteClipImage.fitting(png), png)
    }

    func testBytesThatAreNoImageCannotBeFitted() {
        XCTAssertNil(RemoteClipImage.fitting(Data(count: 2000), maxBytes: 1000))
    }
}

/// cap: the catalog and menu say what ⌥⇧C does now, and annotating has its own key.
final class CapLabelTests: XCTestCase {
    func testCaptureLabelsMatchWhatTheKeysDo() throws {
        let entries = KeybindingsCatalog.entries(leader: .option)
        let capture = try XCTUnwrap(entries.first { $0.action == "capture-annotate" })
        XCTAssertEqual(capture.title, "Capture")
        XCTAssertEqual(capture.shortcut, "⌥ ⇧ C")
        let pencil = try XCTUnwrap(entries.first { $0.action == "capture-pencil" })
        XCTAssertEqual(pencil.shortcut, "⌥ ⇧ A")
        XCTAssertEqual(KeybindingsCatalog.category(for: "capture-pencil"), .captureDelight)
        XCTAssertFalse(entries.contains { $0.title.contains("Capture & annotate") })
        let keys = Dictionary(grouping: BindingKey.all, by: \.action)
        XCTAssertEqual(keys["capture-pencil"]?.first?.code, .keyboardA)
        XCTAssertEqual(keys["capture-pencil"]?.first?.flags, [.alternate, .shift])
        XCTAssertEqual(keys.values.flatMap { $0 }.filter { $0.code == .keyboardA && $0.flags == [.alternate, .shift] }.count, 1, "⌥⇧A is only this")
    }
}
