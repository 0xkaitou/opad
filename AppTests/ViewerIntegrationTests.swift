import AVFoundation
import PDFKit
import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import OPad

/// The Viewer tile, Signed, Omacut and Hype through the real app types.
@MainActor final class ViewerIntegrationTests: XCTestCase {
    private var dir: URL!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "viewer-" + UUID().uuidString)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func until(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func png(_ name: String, in folder: URL? = nil, size: CGSize = CGSize(width: 40, height: 20)) throws -> URL {
        let url = (folder ?? dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in UIColor.red.setFill(); ctx.fill(CGRect(origin: .zero, size: size)) }
        try XCTUnwrap(image.pngData()).write(to: url)
        return url
    }

    private func pdf(_ name: String, pages: Int = 2) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).writePDF(to: url) { ctx in
            for i in 0..<pages {
                ctx.beginPage()
                ("Page \(i + 1) contract" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
        return url
    }

    /// A 2 s, 64x64 H.264 movie, 10 frames a second.
    private func movie(_ name: String) async throws -> URL {
        let url = dir.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<20 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(frame * 12), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    // MARK: Opening

    func testFilesReturnOnMediaOpensAViewerWindow() async throws {
        let wm = WindowManager(storage: dir)
        let image = try png("Shared/photo.png")
        let files = FilesController(documents: dir, defaults: defaults)
        files.wm = wm
        let item = FileItem(path: image.path, name: "photo.png", isDirectory: false, size: 10, modified: nil)
        XCTAssertEqual(files.actions(for: item, in: 0).first, .openInWindow)
        XCTAssertEqual(files.title(.openInWindow, for: item, in: 0), "Open in Window")
        files.open(item, in: 0)   // Return
        let tile = try XCTUnwrap(wm.currentTile)
        XCTAssertEqual(tile.kind, .viewer)
        XCTAssertEqual(tile.address, "Shared/photo.png", "kept relative to Documents")
        XCTAssertEqual(wm.context(for: tile).title, "photo.png")
        let text = FileItem(path: dir.appendingPathComponent("a.zip").path, name: "a.zip", isDirectory: false, size: 1, modified: nil)
        XCTAssertFalse(files.actions(for: text, in: 0).contains(.openInWindow))
        XCTAssertNil(wm.openViewer(path: "/x/a.zip"))
        XCTAssertEqual(wm.desk.current.root?.tiles.filter { $0.kind == .viewer }.count, 1)
    }

    func testImportCopiesIntoSharedUnderAFreeNameAndOpensTheViewer() throws {
        let wm = WindowManager(storage: dir)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-in-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let source = try png("scan.png", in: outside)
        _ = try png("Shared/scan.png")
        let imported = try XCTUnwrap(wm.importFile(source))
        XCTAssertEqual(FilePath.name(imported), "scan (2).png", "an existing file is never overwritten")
        XCTAssertEqual(wm.currentTile?.kind, .viewer)
        XCTAssertEqual(wm.currentTile?.address, "Shared/scan (2).png")
        let other = outside.appendingPathComponent("data.bin")
        try Data([1, 2, 3]).write(to: other)
        let kept = try XCTUnwrap(wm.importFile(other))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept))
        XCTAssertEqual(wm.desk.current.root?.tiles.filter { $0.kind == .viewer }.count, 1, "only media opens a Viewer")
    }

    // MARK: Images

    func testImageViewerLoadsStepsAndPersistsTheFile() async throws {
        let wm = WindowManager(storage: dir)
        let a = try png("Pics/a.png"), b = try png("Pics/b.png", size: CGSize(width: 10, height: 30))
        _ = try png("Pics/c.jpg.txt")
        let id = try XCTUnwrap(wm.openViewer(path: a.path))
        let viewer = ViewerController(documents: dir)
        viewer.onPathChange = { [weak wm] path in wm?.setViewerPath(path, for: id) }
        viewer.load(a.path)
        try await until("the image") { viewer.image != nil }
        XCTAssertEqual(viewer.media, .image)
        XCTAssertEqual(viewer.siblingCount, 2)
        viewer.boxSize = CGSize(width: 400, height: 400)
        XCTAssertTrue(viewer.handle(.zoomIn))
        XCTAssertFalse(viewer.transform.isFit)
        XCTAssertTrue(viewer.handle(.rotateRight))
        XCTAssertEqual(viewer.transform.quarterTurns, 1)
        XCTAssertTrue(viewer.escape(), "Esc first puts the image back to fit")
        XCTAssertTrue(viewer.transform.isFit)
        XCTAssertFalse(viewer.escape(), "nothing left: Esc is the window manager's")
        viewer.handle(.next)
        XCTAssertEqual(viewer.path, b.path)
        XCTAssertTrue(viewer.transform.isFit, "a new image starts fitted")
        XCTAssertEqual(wm.desk.current.root?.tiles.first { $0.id == id }?.address, "Pics/b.png")
        try await until("the next image") { viewer.image?.size == CGSize(width: 10, height: 30) }
        viewer.handle(.next)
        XCTAssertEqual(viewer.path, a.path, "wraps around")
    }

    func testMissingFileSaysSo() throws {
        let viewer = ViewerController(documents: dir)
        viewer.load(dir.appendingPathComponent("gone.png").path)
        XCTAssertTrue(viewer.missing)
    }

    /// A file that is there but damaged says so instead of "isn't there" (image) or a blank page (PDF, clip).
    func testDamagedFilesSayTheyCannotBeOpened() async throws {
        for name in ["bad.png", "bad.pdf", "bad.mp4"] {
            let url = dir.appendingPathComponent(name)
            try Data("not really \(name)".utf8).write(to: url)
            let viewer = ViewerController(documents: dir)
            viewer.load(url.path)
            try await until("\(name) is reported unreadable") { viewer.unreadable }
            XCTAssertFalse(viewer.missing, name)
            XCTAssertNil(viewer.player, "\(name): no player left running on a damaged file")
        }
        let good = try pdf("good.pdf")
        let viewer = ViewerController(documents: dir)
        viewer.load(good.path)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(viewer.unreadable)
    }

    func testViewerTileHostsEachMedia() async throws {
        let wm = WindowManager(storage: dir)
        let image = try png("x.png"), doc = try pdf("x.pdf")
        for url in [image, doc] {
            let tile = Tile(kind: .viewer, address: ViewerAddress.address(for: url.path, documents: dir.path))
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            let host = UIHostingController(rootView: ViewerTile(wm: wm, tile: tile, focused: true).frame(width: 600, height: 400))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(wm.context(for: tile).title, url.lastPathComponent)
            window.isHidden = true
        }
    }

    // MARK: PDF, Signed

    func testPDFFindAndSignedCopy() async throws {
        let doc = try pdf("Lease.pdf")
        let viewer = ViewerController(documents: dir)
        viewer.load(doc.path)
        XCTAssertEqual(viewer.media, .pdf)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        view.document = PDFDocument(url: doc)
        view.autoScales = true
        viewer.attach(view)
        view.layoutIfNeeded()
        XCTAssertEqual(viewer.pageLabel, "1 / 2")

        viewer.findText = "page 2"
        viewer.find(backwards: false)
        XCTAssertFalse(viewer.findMiss)
        XCTAssertEqual(view.currentSelection?.pages.first.map { view.document!.index(for: $0) }, 1)
        viewer.findText = "nowhere"
        viewer.find(backwards: false)
        XCTAssertTrue(viewer.findMiss)

        viewer.saveSigned()
        XCTAssertEqual(viewer.status, "Sign on the page first")
        viewer.toggleSigning()
        XCTAssertTrue(viewer.signing)
        viewer.canvas.frame = view.frame
        func sign() {
            var points: [PKStrokePoint] = []
            for i in 0..<10 {
                let x = CGFloat(100 + i * 10), y = CGFloat(200 + (i % 2) * 8)
                let point = PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: Double(i) * 0.01,
                                          size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: CGFloat.pi / 2)
                points.append(point)
            }
            viewer.canvas.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))])
        }
        view.go(to: view.document!.page(at: 0)!)
        sign()
        viewer.saveSigned()
        XCTAssertFalse(viewer.signing, "saving ends signing")
        let signed = dir.appendingPathComponent("Lease (signed).pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: signed.path), viewer.status)
        XCTAssertEqual(PDFDocument(url: signed)?.pageCount, 2)
        XCTAssertEqual(PDFDocument(url: doc)?.pageCount, 2, "the original is untouched")
        viewer.toggleSigning(); sign(); viewer.saveSigned()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Lease (signed) (2).pdf").path), "never overwrites")
        viewer.toggleSigning()
        XCTAssertTrue(viewer.escape())
        XCTAssertFalse(viewer.signing, "Esc cancels signing")
    }

    // MARK: Omacut

    func testTrimExportsAClipToShared() async throws {
        let clip = try await movie("clip.mov")
        let viewer = ViewerController(documents: dir)
        viewer.load(clip.path)
        XCTAssertEqual(viewer.media, .video)
        XCTAssertNotNil(viewer.player)
        try await until("the duration") { viewer.trim.duration > 1.5 }
        viewer.exportTrim()
        XCTAssertFalse(viewer.busy, "the whole clip is not a cut")
        viewer.seek(0.5)
        XCTAssertTrue(viewer.handle(.markIn))
        XCTAssertTrue(viewer.trimming)
        viewer.seek(1.5)
        viewer.handle(.markOut)
        XCTAssertEqual(viewer.trim.start, 0.5, accuracy: 0.01)
        XCTAssertEqual(viewer.trim.end, 1.5, accuracy: 0.01)
        viewer.exportTrim()
        XCTAssertTrue(viewer.busy)
        try await until("the export", timeout: 30) { !viewer.busy }
        let out = dir.appendingPathComponent("Shared/clip (trim).mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path), viewer.status)
        let duration = try await AVURLAsset(url: out).load(.duration).seconds
        XCTAssertEqual(duration, 1.0, accuracy: 0.25)
        XCTAssertTrue(viewer.escape())
        XCTAssertFalse(viewer.trimming, "Esc closes the trim bar")
        viewer.teardown()
    }

    // MARK: Hype

    func testPresentShowsSlidesOverTheShellAndKeysDriveThem() throws {
        let wm = WindowManager(storage: dir)
        wm.presentation = SlideDeck(markdown: "# One\n---\n- two\n---\nthree")
        XCTAssertEqual(PresentationKeyView.name(.keyboardRightArrow), "right")
        XCTAssertEqual(PresentationKeyView.name(.keyboardSpacebar), "space")
        XCTAssertEqual(PresentationKeyView.name(.keyboardEscape), "escape")
        XCTAssertNil(PresentationKeyView.name(.keyboardA))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let host = UIHostingController(rootView: PresentationView(wm: wm))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        XCTAssertNotNil(host.view)
        wm.presentationKey(try XCTUnwrap(SlideDeck.key(named: "right")))
        wm.presentationKey(try XCTUnwrap(SlideDeck.key(named: "space")))
        XCTAssertEqual(wm.presentation?.counter, "3 / 3")
        wm.presentationKey(try XCTUnwrap(SlideDeck.key(named: "left")))
        XCTAssertEqual(wm.presentation?.current, "- two")
        wm.presentationKey(try XCTUnwrap(SlideDeck.key(named: "escape")))
        XCTAssertNil(wm.presentation, "Esc ends the show")
        window.isHidden = true
        XCTAssertNotNil(ViewerKeyView.name(.keyboardLeftArrow))
    }
}
