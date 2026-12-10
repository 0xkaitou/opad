import CoreGraphics
import XCTest

/// The Viewer (images, video, audio, PDF), Signed, Omacut and Hype rules.
final class ViewerTests: XCTestCase {
    func testMediaKinds() {
        XCTAssertEqual(ViewerMedia.of("Photo.HEIC"), .image)
        XCTAssertEqual(ViewerMedia.of("scan.pdf"), .pdf)
        XCTAssertEqual(ViewerMedia.of("clip.mov"), .video)
        XCTAssertEqual(ViewerMedia.of("song.m4a"), .audio)
        XCTAssertNil(ViewerMedia.of("notes.md"))
        XCTAssertNil(ViewerMedia.of("archive.zip"))
        XCTAssertTrue(ViewerMedia.opensInViewer("a.png"))
        XCTAssertFalse(ViewerMedia.opensInViewer("a.txt"))
        XCTAssertTrue(ViewerMedia.video.trims)
        XCTAssertTrue(ViewerMedia.audio.trims)
        XCTAssertFalse(ViewerMedia.pdf.trims)
    }

    func testSiblingsStepThroughTheSameKindInNameOrderAndWrap() {
        let names = ["b.png", "a 10.png", "a 2.png", "doc.pdf", ".hidden.png", "song.mp3"]
        let list = ViewerSiblings.list(of: "/d/a 2.png", names: names)
        XCTAssertEqual(list, ["/d/a 2.png", "/d/a 10.png", "/d/b.png"])
        XCTAssertEqual(ViewerSiblings.step(from: "/d/a 2.png", in: list, by: 1), "/d/a 10.png")
        XCTAssertEqual(ViewerSiblings.step(from: "/d/a 2.png", in: list, by: -1), "/d/b.png")
        XCTAssertEqual(ViewerSiblings.step(from: "/d/b.png", in: list, by: 1), "/d/a 2.png")
        XCTAssertEqual(ViewerSiblings.list(of: "/d/doc.pdf", names: names), ["/d/doc.pdf"])
        XCTAssertEqual(ViewerSiblings.step(from: "/d/doc.pdf", in: ["/d/doc.pdf"], by: 1), "/d/doc.pdf")
        XCTAssertEqual(ViewerSiblings.list(of: "/d/gone.png", names: names), ["/d/gone.png"], "a file not in the listing stays alone")
    }

    func testImageZoomClampsAndPanOnlyWhenZoomedIn() {
        var t = ImageTransform()
        XCTAssertTrue(t.isFit)
        t.pan(by: CGSize(width: 30, height: 0))
        XCTAssertEqual(t.offset, .zero, "a fitted image does not pan")
        t.zoomIn()
        XCTAssertEqual(t.zoom, 1.25, accuracy: 1e-9)
        t.pan(by: CGSize(width: 30, height: -10))
        XCTAssertEqual(t.offset, CGSize(width: 30, height: -10))
        t.zoomOut()
        XCTAssertEqual(t.offset, .zero, "back at fit the pan resets")
        for _ in 0..<100 { t.zoomIn() }
        XCTAssertEqual(t.zoom, ImageTransform.maxZoom)
        for _ in 0..<100 { t.zoomOut() }
        XCTAssertEqual(t.zoom, ImageTransform.minZoom)
        t.fit()
        XCTAssertTrue(t.isFit)
    }

    func testRotationWrapsAndSwapsTheFittedSize() {
        var t = ImageTransform()
        t.rotate(clockwise: false)
        XCTAssertEqual(t.quarterTurns, 3)
        XCTAssertEqual(t.degrees, 270)
        t.rotate(clockwise: true)
        t.rotate(clockwise: true)
        XCTAssertEqual(t.quarterTurns, 1)
        let box = CGSize(width: 800, height: 600)
        XCTAssertEqual(ImageTransform.fitted(CGSize(width: 400, height: 200), in: box), CGSize(width: 800, height: 400))
        XCTAssertEqual(ImageTransform.fitted(CGSize(width: 400, height: 200), in: box, quarterTurns: 1), CGSize(width: 300, height: 600))
        XCTAssertEqual(ImageTransform.fitted(.zero, in: box), .zero)
        var actual = ImageTransform()
        actual.actualSize(image: CGSize(width: 1600, height: 800), in: box)
        XCTAssertEqual(actual.zoom, 2, accuracy: 1e-9, "1600 px fitted to 800 pt: actual pixels is 2x")
    }

    func testKeysPerMedia() {
        XCTAssertEqual(ViewerKey.map(characters: nil, named: "right", media: .image), .next)
        XCTAssertEqual(ViewerKey.map(characters: nil, named: "right", media: .pdf), .pageDown)
        XCTAssertEqual(ViewerKey.map(characters: nil, named: "space", media: .video), .playPause)
        XCTAssertEqual(ViewerKey.map(characters: nil, named: "space", shift: true, media: .pdf), .pageUp)
        XCTAssertEqual(ViewerKey.map(characters: "r", media: .image), .rotateRight)
        XCTAssertEqual(ViewerKey.map(characters: "R", media: .image), .rotateLeft)
        XCTAssertNil(ViewerKey.map(characters: "r", media: .pdf))
        XCTAssertEqual(ViewerKey.map(characters: "i", media: .audio), .markIn)
        XCTAssertEqual(ViewerKey.map(characters: "o", media: .video), .markOut)
        XCTAssertNil(ViewerKey.map(characters: "i", media: .image))
        XCTAssertEqual(ViewerKey.map(characters: "f", command: true, media: .pdf), .find)
        XCTAssertEqual(ViewerKey.map(characters: "g", shift: true, command: true, media: .pdf), .findPrevious)
        XCTAssertNil(ViewerKey.map(characters: "f", command: true, media: .image))
        XCTAssertEqual(ViewerKey.map(characters: "0", command: true, media: .image), .fit)
        XCTAssertEqual(ViewerKey.map(characters: "+", media: .pdf), .zoomIn)
        XCTAssertEqual(ViewerKey.map(characters: nil, named: "escape", media: .image), .escape)
        XCTAssertNil(ViewerKey.map(characters: "x", media: .image))
    }

    func testTrimRangeClampsAndKeepsAMinimumClip() {
        var r = TrimRange(duration: 10)
        XCTAssertFalse(r.isTrimmed, "the whole file is not a cut")
        r.setIn(2.5)
        r.setOut(7)
        XCTAssertTrue(r.isTrimmed)
        XCTAssertEqual(r.length, 4.5, accuracy: 1e-9)
        XCTAssertEqual(r.fractions.start, 0.25, accuracy: 1e-9)
        r.setIn(9)
        XCTAssertEqual(r.start, 7 - TrimRange.minimum, accuracy: 1e-9, "In never passes Out")
        r.setOut(-5)
        XCTAssertEqual(r.end, r.start + TrimRange.minimum, accuracy: 1e-9, "Out never passes In")
        r.setOut(99)
        XCTAssertEqual(r.end, 10)
        r.setIn(-3)
        XCTAssertEqual(r.start, 0)
        XCTAssertFalse(r.isTrimmed)
        r.setIn(1); r.reset()
        XCTAssertEqual(r.start, 0); XCTAssertEqual(r.end, 10)
        XCTAssertFalse(TrimRange(duration: .nan).isTrimmed)
        XCTAssertEqual(TrimRange(duration: .infinity).duration, 0)
    }

    func testClock() {
        XCTAssertEqual(TrimRange.clock(0), "0:00.0")
        XCTAssertEqual(TrimRange.clock(65.34), "1:05.3")
        XCTAssertEqual(TrimRange.clock(3723), "1:02:03.0")
        XCTAssertEqual(TrimRange.clock(-1), "0:00.0")
    }

    func testOutputsNeverOverwrite() {
        XCTAssertEqual(ViewerOutput.signedName(for: "/d/Lease.pdf", taken: []), "Lease (signed).pdf")
        XCTAssertEqual(ViewerOutput.signedName(for: "/d/Lease.pdf", taken: ["Lease (signed).pdf"]), "Lease (signed) (2).pdf")
        XCTAssertEqual(ViewerOutput.signedName(for: "/d/Lease.pdf", taken: ["Lease (signed).pdf", "Lease (signed) (2).pdf"]),
                       "Lease (signed) (3).pdf")
        XCTAssertEqual(ViewerOutput.trimmedName(for: "/d/clip.mov", taken: []), "clip (trim).mp4")
        XCTAssertEqual(ViewerOutput.trimmedName(for: "/d/clip.mov", taken: ["clip (trim).mp4"]), "clip (trim) (2).mp4")
        XCTAssertEqual(ViewerOutput.trimmedName(for: "/d/song.mp3", taken: [], audioOnly: true), "song (trim).m4a")
        XCTAssertEqual(ViewerOutput.signedFolder(for: "/docs/Work/a.pdf", local: true, shared: "/docs/Shared"), "/docs/Work")
        XCTAssertEqual(ViewerOutput.signedFolder(for: "/tmp/x/a.pdf", local: false, shared: "/docs/Shared"), "/docs/Shared")
    }

    func testSignaturePlacementFlipsIntoTheDrawingContext() {
        let box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let r = SignaturePlacement.drawingRect(pageRect: CGRect(x: 100, y: 100, width: 200, height: 50), mediaBox: box)
        XCTAssertEqual(r, CGRect(x: 100, y: 642, width: 200, height: 50))
        let shifted = CGRect(x: 10, y: 20, width: 612, height: 792)
        XCTAssertEqual(SignaturePlacement.drawingRect(pageRect: CGRect(x: 110, y: 120, width: 200, height: 50), mediaBox: shifted),
                       CGRect(x: 100, y: 642, width: 200, height: 50), "the media box origin is taken off")
    }

    func testAddressesKeepDocumentsRelative() {
        let docs = "/var/app/Documents"
        XCTAssertEqual(ViewerAddress.address(for: "/var/app/Documents/Shared/a.png", documents: docs), "Shared/a.png")
        XCTAssertEqual(ViewerAddress.path(for: "Shared/a.png", documents: "/new/Documents"), "/new/Documents/Shared/a.png")
        XCTAssertEqual(ViewerAddress.address(for: "/tmp/files-1/a.png", documents: docs), "/tmp/files-1/a.png")
        XCTAssertEqual(ViewerAddress.path(for: "/tmp/files-1/a.png", documents: docs), "/tmp/files-1/a.png")
        XCTAssertTrue(ViewerAddress.isLocal("/var/app/Documents/x.pdf", documents: docs))
        XCTAssertFalse(ViewerAddress.isLocal("/var/app/DocumentsX/x.pdf", documents: docs))
    }

    // MARK: Hype

    func testSlidesSplitAtRulesOutsideCodeFences() {
        let md = """
        # Title

        ---
        ## Two
        - a
        ```
        ---
        ```
        ----

        ---
        Last
        """
        let slides = MarkdownSlides.split(md)
        XCTAssertEqual(slides.count, 3, "the empty slide is dropped and the fenced --- stays")
        XCTAssertEqual(slides[0], "# Title")
        XCTAssertTrue(slides[1].contains("```\n---\n```"))
        XCTAssertEqual(slides[2], "Last")
        XCTAssertEqual(MarkdownSlides.split("just one"), ["just one"])
        XCTAssertEqual(MarkdownSlides.split("\n---\n\n"), [])
        XCTAssertFalse(MarkdownSlides.isRule("- - -x"))
        XCTAssertFalse(MarkdownSlides.isRule("--"))
    }

    func testSlideBlocks() {
        let blocks = MarkdownSlides.blocks("""
        # Big idea
        Some **bold**
        text here

        - one
        2. two
        > quoted
        ```swift
        let x = 1
        ```
        #hashtag
        """)
        XCTAssertEqual(blocks, [
            .heading(1, "Big idea"),
            .paragraph("Some **bold** text here"),
            .bullet("one"),
            .numbered("2", "two"),
            .quote("quoted"),
            .code("let x = 1"),
            .paragraph("#hashtag"),
        ])
    }

    func testDeckNavigationAndKeys() {
        var deck = SlideDeck(markdown: "A\n---\nB\n---\nC")
        XCTAssertEqual(deck.counter, "1 / 3")
        deck.apply(.previous)
        XCTAssertEqual(deck.index, 0, "no slide before the first")
        deck.apply(.next); deck.apply(.next); deck.apply(.next)
        XCTAssertEqual(deck.current, "C", "no slide after the last")
        deck.apply(.first)
        XCTAssertEqual(deck.current, "A")
        deck.apply(.last)
        XCTAssertEqual(deck.counter, "3 / 3")
        XCTAssertFalse(deck.apply(.close))
        XCTAssertTrue(SlideDeck(markdown: "  \n").isEmpty)
        XCTAssertEqual(SlideDeck.key(named: "right"), .next)
        XCTAssertEqual(SlideDeck.key(named: "space"), .next)
        XCTAssertEqual(SlideDeck.key(named: "space", shift: true), .previous)
        XCTAssertEqual(SlideDeck.key(named: "left"), .previous)
        XCTAssertEqual(SlideDeck.key(named: "escape"), .close)
        XCTAssertNil(SlideDeck.key(named: "q"))
    }

    func testViewerIsATileKindWithItsOwnGlyphAndBadge() {
        XCTAssertEqual(TileKind(rawValue: "viewer"), .viewer)
        XCTAssertEqual(DockGlyph.glyph(.viewer), BarGlyph.g(0xF02E9))
        XCTAssertNotNil(BarGlyphMetrics.ink[0xF02E9])
        XCTAssertEqual(DockGlyph.badgeANSI(.viewer), 13)
    }
}
