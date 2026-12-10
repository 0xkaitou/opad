import XCTest

final class DockModelTests: XCTestCase {
    func testPositionAndVisibilityNormalize() {
        XCTAssertEqual(DockPosition.normalized("LEFT"), .left)
        XCTAssertEqual(DockPosition.normalized("nonsense"), .bottom)
        XCTAssertEqual(DockPosition.normalized(nil), .bottom)
        XCTAssertEqual(DockVisibility.normalized(nil), .firstApp)
        XCTAssertEqual(DockVisibility.normalized("first-app"), .firstApp)
        XCTAssertEqual(DockVisibility.normalized("off"), .off)
        XCTAssertEqual(DockVisibility.normalized(nil, autohide: true), .hidden, "legacy autohide maps to hidden")
        XCTAssertEqual(DockVisibility.normalized("always", autohide: true), .always)
    }

    func testPinsNormalized() {
        let c = DockConfig(position: nil, visibility: nil, autohide: nil, pinned: [" terminal ", "web.desktop", "terminal", ""])
        XCTAssertEqual(DockModel.normalizedPins(c), ["terminal", "web"])
        XCTAssertEqual(DockModel.normalizedPins(nil), DockModel.defaultPinned)
        XCTAssertEqual(DockModel.pin("notes", in: ["web"]), ["web", "notes"])
        XCTAssertEqual(DockModel.pin("web", in: ["web"]), ["web"])
        XCTAssertEqual(DockModel.unpin("web", in: ["web", "notes"]), ["notes"])
    }

    func testNearestEdgeNeverTop() {
        XCTAssertEqual(DockModel.nearestEdge(x: 5, y: 400, width: 1000, height: 800), .left)
        XCTAssertEqual(DockModel.nearestEdge(x: 995, y: 400, width: 1000, height: 800), .right)
        
        XCTAssertNotEqual(DockModel.nearestEdge(x: 500, y: 2, width: 1000, height: 800), .top)
        XCTAssertEqual(DockModel.nearestEdge(x: 500, y: 790, width: 1000, height: 800), .bottom)
    }

    func testTuckRules() {
        XCTAssertTrue(DockModel.isTucked(.off, workspaceOccupied: false, fullscreen: false, revealed: true))
        XCTAssertFalse(DockModel.isTucked(.always, workspaceOccupied: true, fullscreen: false))
        XCTAssertTrue(DockModel.isTucked(.always, workspaceOccupied: true, fullscreen: true))
        XCTAssertFalse(DockModel.isTucked(.firstApp, workspaceOccupied: false, fullscreen: false))
        XCTAssertTrue(DockModel.isTucked(.firstApp, workspaceOccupied: true, fullscreen: false))
        XCTAssertTrue(DockModel.isTucked(.hidden, workspaceOccupied: false, fullscreen: false))
        XCTAssertFalse(DockModel.isTucked(.hidden, workspaceOccupied: false, fullscreen: false, revealed: true))
    }

    func testFrameAndInsets() {
        let b = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let f = DockModel.frame(position: .bottom, count: 5, in: b)
        XCTAssertEqual(f.midX, 500, accuracy: 0.01)
        XCTAssertEqual(f.height, DockModel.slot)
        XCTAssertTrue(b.contains(f))
        let l = DockModel.frame(position: .left, count: 3, in: b)
        XCTAssertEqual(l.width, DockModel.slot)
        XCTAssertEqual(l.midY, 400, accuracy: 0.01)
        XCTAssertEqual(DockModel.reservedInsets(position: .left, visibility: .always).left, DockModel.thickness)
        XCTAssertEqual(DockModel.reservedInsets(position: .bottom, visibility: .hidden).bottom, 0)
    }

    func testStockGeometry() {
        // DockWindow.qml: iconSize 36, iconInset 6 -> slot 48, gap 3 off the edge, slots touch, pulse 0.7.
        XCTAssertEqual(DockModel.slot, 48)
        XCTAssertEqual(DockModel.gap, 3)
        XCTAssertEqual(DockModel.thickness, 51)
        XCTAssertEqual(DockModel.pulseOpacity, 0.7)
        let b = CGRect(x: 0, y: 0, width: 1000, height: 800)
        // Apps slot + 5 apps = 6 slots; apps slot + 2 apps = 3 slots; an empty dock still shows the apps slot.
        // Bottom rests 10 pt off the area (was 3, y 749): with the 10 pt outer gap its slots start 20 pt above the
        // physical edge, out of the iPadOS Home / Dock zone a trackpad pointer cannot be kept out of. Sides keep 3.
        XCTAssertEqual(DockModel.frame(position: .bottom, count: 5, in: b), CGRect(x: 356, y: 749, width: 288, height: 48))
        XCTAssertEqual(DockModel.frame(position: .right, count: 2, in: b), CGRect(x: 949, y: 328, width: 48, height: 144))
        XCTAssertEqual(DockModel.frame(position: .bottom, count: 0, in: b).width, 48)
        XCTAssertEqual(DockModel.hoverScale, 1.15)
        XCTAssertEqual(DockModel.frame(position: .top, count: 0, in: b).minY, 3)
    }

    func testItemsPinnedThenRunningMinimizedStillListed() {
        let w1 = UUID(), w2 = UUID(), w3 = UUID()
        let items = DockModel.items(pinned: ["terminal", "web"], windows: [
            (w1, .terminal, "t", false), (w2, .terminal, "t2", true), (w3, .share, "files", true)])
        XCTAssertEqual(items.map(\.id), ["pin:terminal", "pin:web", "win:" + w3.uuidString])
        XCTAssertEqual(items[0].running, 2)
        XCTAssertFalse(items[0].minimized)
        XCTAssertEqual(items[1].running, 0)
        XCTAssertTrue(items[2].minimized)
    }

    func testOccupiedForBothLayouts() {
        XCTAssertFalse(DockModel.occupied(isFloating: false, tileCount: 0, visibleFloating: 0))
        XCTAssertTrue(DockModel.occupied(isFloating: false, tileCount: 2, visibleFloating: 0))
        XCTAssertFalse(DockModel.occupied(isFloating: true, tileCount: 2, visibleFloating: 0), "only-minimized floating workspace counts as empty")
        XCTAssertTrue(DockModel.occupied(isFloating: true, tileCount: 2, visibleFloating: 1))
        // first-app: out on an empty tiled workspace, tucks once the first tile opens, revealed on demand.
        XCTAssertFalse(DockModel.isTucked(.firstApp, workspaceOccupied: DockModel.occupied(isFloating: false, tileCount: 0, visibleFloating: 0), fullscreen: false))
        XCTAssertTrue(DockModel.isTucked(.firstApp, workspaceOccupied: DockModel.occupied(isFloating: false, tileCount: 1, visibleFloating: 0), fullscreen: false))
        XCTAssertFalse(DockModel.isTucked(.firstApp, workspaceOccupied: true, fullscreen: false, revealed: true))
    }

    func testAlwaysReservesEdgeForWindows() {
        let b = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let t = DockModel.thickness
        // Omarchy 4.6: every edge sits flush at 3 pt gap + 48 pt slot = 51 pt.
        XCTAssertEqual(DockModel.thickness(.bottom), 51)
        XCTAssertEqual(DockModel.contentBounds(b, position: .bottom, visibility: .always, tucked: false), CGRect(x: 0, y: 0, width: 1000, height: 600 - 51))
        XCTAssertEqual(DockModel.contentBounds(b, position: .left, visibility: .always, tucked: false), CGRect(x: t, y: 0, width: 1000 - t, height: 600))
        XCTAssertEqual(DockModel.contentBounds(b, position: .right, visibility: .always, tucked: false), CGRect(x: 0, y: 0, width: 1000 - t, height: 600))
        for v in [DockVisibility.firstApp, .hidden, .off] { XCTAssertEqual(DockModel.contentBounds(b, position: .bottom, visibility: v, tucked: false), b) }
        XCTAssertEqual(DockModel.contentBounds(b, position: .bottom, visibility: .always, tucked: true), b, "fullscreen/monocle tuck gives the space back")
    }

    func testSettersKeepPinsAndDropAutohide() {
        let base = DockConfig(position: "left", visibility: nil, autohide: true, pinned: ["web"])
        let v = DockModel.setting(visibility: .always, in: base)
        XCTAssertEqual(v.visibility, "always"); XCTAssertNil(v.autohide); XCTAssertEqual(v.pinned, ["web"]); XCTAssertEqual(v.position, "left")
        let p = DockModel.setting(position: .right, in: v)
        XCTAssertEqual(p.position, "right"); XCTAssertEqual(p.visibility, "always")
        XCTAssertEqual(DockModel.setting(position: .bottom, in: nil).position, "bottom")
    }

    func testMenuLayoutDockAndLockEntries() {
        let context = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "", showsHeaders: false, animationsEnabled: true,
                                         barHidden: false, telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false,
                                         monocleActive: false, followFocus: false, currentLayout: .floating, defaultLayout: .tiling,
                                         dockVisibility: .always, dockPosition: .left, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        let root = OmarchyMenuCatalog.buildRoot(context: context)
        func find(_ id: String, in item: OmarchyMenuItem) -> OmarchyMenuItem? {
            if item.id == id { return item }
            for c in item.children ?? [] { if let f = find(id, in: c) { return f } }
            return nil
        }
        XCTAssertEqual(find("setup.layout.floating", in: root)?.checked, true)
        XCTAssertEqual(find("setup.layout.tiling", in: root)?.checked, false)
        XCTAssertEqual(find("setup.layout.defaultTiling", in: root)?.checked, true)
        XCTAssertEqual(find("setup.layout.defaultFloating", in: root)?.action, .setDefaultLayout(.floating))
        XCTAssertEqual(find("setup.layout.tiling", in: root)?.action, .setWorkspaceLayout(.tiling))
        XCTAssertEqual(find("setup.dock.visibility.always", in: root)?.checked, true)
        XCTAssertEqual(find("setup.dock.visibility.hidden", in: root)?.action, .setDockVisibility(.hidden))
        XCTAssertEqual(find("setup.dock.position.left", in: root)?.checked, true)
        XCTAssertEqual(find("setup.dock.position.right", in: root)?.action, .setDockPosition(.right))
        XCTAssertEqual(find("setup.dock.background.auto", in: root)?.checked, true)
        XCTAssertEqual(find("setup.dock.background.glassy", in: root)?.action, .setDockBackground(.glassy))
        XCTAssertEqual(find("setup.dock.background.none", in: root)?.action, .setDockBackground(.none))
        XCTAssertEqual(find("setup.input.graveAsEscape", in: root)?.action, .toggleGraveAsEscape)
        XCTAssertEqual(find("system.lockOPad", in: root)?.action, .lockOPad)
    }

    // MARK: Omarchy 4.6 flush edge geometry & glassy/clear shelf

    func testFlushEdgeGeometryFollowsUpstreamDock() {
        for edge in DockPosition.allCases {
            XCTAssertEqual(DockModel.edgeGap(edge), DockModel.gap)
            XCTAssertEqual(DockModel.thickness(edge), 51)
            XCTAssertEqual(DockModel.tuckDistance(edge), 51)
            XCTAssertEqual(DockModel.touchStripLift(edge), 0)
        }
        XCTAssertEqual(DockModel.pointerBandDepth, 48)

        let screen = CGRect(x: 0, y: 0, width: 1210, height: 808)
        let frame = DockModel.frame(position: .bottom, count: 6, in: screen)
        XCTAssertEqual(screen.maxY - frame.maxY, 3, "bottom dock sits flush at 3 pt gap like Omarchy 4.6")
        XCTAssertEqual(frame.height, 48)
        XCTAssertGreaterThanOrEqual(frame.minY + DockModel.tuckDistance(.bottom), screen.maxY)

        let strip = DockModel.touchStrip(position: .bottom, frame: frame, in: screen)
        let band = DockModel.pointerBand(position: .bottom, frame: frame, in: screen)
        XCTAssertEqual(strip.maxY, screen.maxY)
        XCTAssertEqual(strip.height, 10)
        XCTAssertEqual(band.maxY, screen.maxY)
        XCTAssertEqual(band.height, 48)
        XCTAssertTrue(band.contains(strip))

        let lf = DockModel.frame(position: .left, count: 3, in: screen)
        XCTAssertEqual(lf.minX, 3)
        XCTAssertEqual(DockModel.touchStrip(position: .left, frame: lf, in: screen), CGRect(x: 0, y: lf.minY - 26, width: 10, height: lf.height + 52))
        XCTAssertEqual(DockModel.pointerBand(position: .left, frame: lf, in: screen), CGRect(x: 0, y: lf.minY - 26, width: 48, height: lf.height + 52))
        let rf = DockModel.frame(position: .right, count: 3, in: screen)
        XCTAssertEqual(DockModel.touchStrip(position: .right, frame: rf, in: screen).maxX, screen.maxX)
        XCTAssertEqual(DockModel.pointerBand(position: .right, frame: rf, in: screen).minX, screen.maxX - 48)
    }

    func testGlassyShelfSlidesWithTheDockAndNeverPopsInMidSlide() {
        // Turning glassy while the dock is out: the shelf goes on at once. Turning glassy as the dock tucks (the
        // first app opens): it waits until the 156 ms slide is over. Never glassy: off.
        for on in [false, true] {
            XCTAssertEqual(DockModel.shelfStep(glassy: true, tucked: false, shelfOn: on), .on)
            XCTAssertEqual(DockModel.shelfStep(glassy: false, tucked: false, shelfOn: on), .off)
            XCTAssertEqual(DockModel.shelfStep(glassy: false, tucked: true, shelfOn: on), .off)
        }
        XCTAssertEqual(DockModel.shelfStep(glassy: true, tucked: true, shelfOn: false), .onAfterTuckOut)
        // A glassy dock that tucks keeps its shelf, so glass and icons slide away together.
        XCTAssertEqual(DockModel.shelfStep(glassy: true, tucked: true, shelfOn: true), .on)
        XCTAssertEqual(DockModel.tuckOutMilliseconds, 156)
        // Tucked, the shelf and its glass halo sit wholly past the edge on every edge, Guided Access or not.
        for edge in DockPosition.allCases {
            for ga in [true, false] {
                XCTAssertGreaterThanOrEqual(DockModel.shelfClearance(edge, guidedAccess: ga), 0, "\(edge) ga=\(ga)")
                XCTAssertEqual(DockModel.tuckOffset(edge, guidedAccess: ga), DockModel.tuckDistance(edge, guidedAccess: ga) + 6)
            }
        }
        XCTAssertEqual(DockModel.shelfClearance(.bottom), 2)
        XCTAssertEqual(DockModel.shelfClearance(.left), 0)
    }

    func testGlassyClearAutoDockBackgroundAndShelfGeometry() {
        XCTAssertEqual(DockBackground.normalized(nil), .auto)
        XCTAssertEqual(DockBackground.normalized("glassy"), .glassy)
        XCTAssertEqual(DockBackground.normalized("none"), .none)
        XCTAssertEqual(DockBackground.normalized(nil, backdrop: true), .glassy)
        XCTAssertEqual(DockBackground.normalized(nil, backdrop: false), .none)

        // Auto is clear on an empty desktop and glassy once the workspace has a window.
        XCTAssertFalse(DockModel.isGlassy(.auto, occupied: false))
        XCTAssertTrue(DockModel.isGlassy(.auto, occupied: true))
        XCTAssertTrue(DockModel.isGlassy(.glassy, occupied: false))
        XCTAssertTrue(DockModel.isGlassy(.glassy, occupied: true))
        XCTAssertFalse(DockModel.isGlassy(.none, occupied: false))
        XCTAssertFalse(DockModel.isGlassy(.none, occupied: true))

        // Upstream DockWindow.qml:413-447: radius = round(48 * 0.2) = 10, fill alpha = 0.35,
        // horizontal wraps icons (height = 44, width = body + 4), vertical keeps full 48 width.
        XCTAssertEqual(DockModel.shelfRadius, 10)
        XCTAssertEqual(DockModel.shelfFillOpacity, 0.35, accuracy: 0.001)
        XCTAssertEqual(DockModel.shelfSize(for: CGSize(width: 336, height: 48), vertical: false), CGSize(width: 340, height: 44))
        XCTAssertEqual(DockModel.shelfSize(for: CGSize(width: 48, height: 336), vertical: true), CGSize(width: 48, height: 340))

        let saved = DockModel.setting(background: .glassy, in: DockConfig(position: "bottom", visibility: "always", autohide: nil, background: nil, backdrop: false, pinned: ["web"]))
        XCTAssertEqual(saved.background, "glassy")
        XCTAssertNil(saved.backdrop)
        XCTAssertEqual(saved.pinned, ["web"])

        let json = Data(#"{"dock":{"position":"bottom","visibility":"always","background":"glassy"}}"#.utf8)
        let applied = ShellJSON.apply(json, to: Config())
        XCTAssertEqual(DockModel.background(applied.dock), .glassy)
    }

    func testBottomDockLiftsAboveSystemPillWhenGuidedAccessIsOff() {
        let screen = CGRect(x: 0, y: 0, width: 1210, height: 808)
        // Guided Access ON -> flush 3 pt.
        XCTAssertEqual(DockModel.edgeGap(.bottom, guidedAccess: true), 3)
        XCTAssertEqual(DockModel.touchStripLift(.bottom, guidedAccess: true), 0)
        let flushFrame = DockModel.frame(position: .bottom, count: 6, in: screen, guidedAccess: true)
        XCTAssertEqual(screen.maxY - flushFrame.maxY, 3)

        // Guided Access OFF -> bottom lifts 20 pt above iPadOS Home pill / system Dock zone.
        XCTAssertEqual(DockModel.edgeGap(.bottom, guidedAccess: false), 20)
        XCTAssertEqual(DockModel.thickness(.bottom, guidedAccess: false), 68)
        XCTAssertEqual(DockModel.tuckDistance(.bottom, guidedAccess: false), 68)
        XCTAssertEqual(DockModel.touchStripLift(.bottom, guidedAccess: false), 20)
        let liftedFrame = DockModel.frame(position: .bottom, count: 6, in: screen, guidedAccess: false)
        XCTAssertEqual(screen.maxY - liftedFrame.maxY, 20)
        XCTAssertGreaterThanOrEqual(liftedFrame.minY + DockModel.tuckDistance(.bottom, guidedAccess: false), screen.maxY)
        let liftedStrip = DockModel.touchStrip(position: .bottom, frame: liftedFrame, in: screen, guidedAccess: false)
        XCTAssertEqual(screen.maxY - liftedStrip.maxY, 20)

        // Sides & top stay flush 3 pt regardless of Guided Access.
        for edge in [DockPosition.top, .left, .right] {
            XCTAssertEqual(DockModel.edgeGap(edge, guidedAccess: false), 3)
            XCTAssertEqual(DockModel.touchStripLift(edge, guidedAccess: false), 0)
        }
    }
}
