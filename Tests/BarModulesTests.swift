import XCTest

/// `bar.layout` (five zones, Omarchy 4.6 module ids, command modules), the indicator cluster and the run-time widget
/// registry behind `POST /v1/bar/widget`.
final class BarModulesTests: XCTestCase {
    private func layout(_ json: String) -> BarZoneLayout? {
        BarZoneLayout.parse(try? JSONSerialization.jsonObject(with: Data(json.utf8)))
    }

    // MARK: Layout

    func testDefaultLayoutIsTodaysBar() {
        let stock = BarZoneLayout.effective(nil)
        XCTAssertEqual(stock, .standard)
        XCTAssertEqual(stock.left.map(\.id), ["omarchy.menu", "omarchy.workspaces"])
        XCTAssertEqual(stock.centerBegin.map(\.id), ["omarchy.indicators"])
        XCTAssertEqual(stock.center.map(\.id), ["omarchy.clock"])
        XCTAssertEqual(stock.centerEnd.map(\.id), [])
        XCTAssertEqual(stock.right.map(\.id), ["omarchy.tray", "omarchy.audio", "omarchy.network", "omarchy.power"])
        XCTAssertEqual(stock.centerBegin, [.indicators(items: nil, alwaysShow: false)], "every indicator, only while active")
        XCTAssertEqual(BarZoneLayout.effective(BarZoneLayout()), .standard, "a layout naming no module keeps the stock bar")
    }

    func testParsesAllFiveZonesWithEveryModuleKind() throws {
        let parsed = try XCTUnwrap(layout(#"""
        {"left": ["omarchy.launcher", "omarchy.workspaces", {"id": "omarchy.spacer", "size": 12}],
         "centerBegin": [{"id": "omarchy.indicators", "items": ["dnd", "web-mic"], "alwaysShow": true}],
         "center": ["omarchy.clock"],
         "centerEnd": ["custom/vpn"],
         "right": [{"id": "load", "type": "command", "exec": "cut -d' ' -f1 /proc/loadavg", "interval": 5,
                    "tooltip": "Load", "onClick": "btop"},
                   "omarchy.tray", "omarchy.audio", "omarchy.network", "omarchy.power", "omarchy.bogus", 7]}
        """#))
        XCTAssertEqual(parsed.left, [.menu, .workspaces, .spacer(12)], "omarchy.launcher is omarchy.menu")
        XCTAssertEqual(parsed.centerBegin, [.indicators(items: ["dnd", "web-mic"], alwaysShow: true)])
        XCTAssertEqual(parsed.center, [.clock])
        XCTAssertEqual(parsed.centerEnd, [.custom("vpn")])
        XCTAssertEqual(parsed.right.map(\.id), ["load", "omarchy.tray", "omarchy.audio", "omarchy.network", "omarchy.power"],
                       "unknown modules are skipped; a command module keeps its zone and place")
        let command = try XCTUnwrap(parsed.commandModules.first)
        XCTAssertEqual(command, BarCommandModule(id: "load", exec: "cut -d' ' -f1 /proc/loadavg", interval: 5, tooltip: "Load", onClick: "btop"))
        XCTAssertEqual(parsed.placedWidgetNames, ["vpn", "load"])
    }

    func testMissingZonesAreEmptyAndCommandModulesNeedAnExec() throws {
        let parsed = try XCTUnwrap(layout(#"{"right": ["omarchy.clock", {"id": "x", "type": "command"}, {"type": "command", "exec": "date"}]}"#))
        XCTAssertEqual(parsed.left, [])
        XCTAssertEqual(parsed.center, [])
        XCTAssertEqual(parsed.right, [.clock])
        XCTAssertNil(layout(#"["omarchy.clock"]"#), "a layout must be an object")
    }

    func testSpacerSizeIsClamped() throws {
        let parsed = try XCTUnwrap(layout(#"{"left": ["omarchy.spacer", {"id": "omarchy.spacer", "size": 900}, {"id": "omarchy.spacer", "size": -3}]}"#))
        XCTAssertEqual(parsed.left, [.spacer(8), .spacer(200), .spacer(0)])
    }

    func testLayoutRoundTripsThroughTheConfigFile() throws {
        let original = try XCTUnwrap(layout(#"""
        {"left": ["omarchy.menu", {"id": "omarchy.spacer", "size": 4}], "center": ["omarchy.clock"],
         "centerBegin": [{"id": "omarchy.indicators", "items": ["dnd"]}],
         "right": [{"id": "up", "type": "command", "exec": "uptime", "interval": 30}, "custom/vpn", "omarchy.power"]}
        """#))
        var prefs = BarPreferences()
        prefs.layout = original
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(BarPreferences.self, from: data)
        XCTAssertEqual(decoded.layout, original)
    }

    func testShellJSONReadsTheBarLayout() throws {
        let doc = #"{"bar": {"position": "bottom", "layout": {"left": ["omarchy.workspaces"], "right": ["omarchy.clock"]}}}"#
        let config = ShellJSON.apply(Data(doc.utf8), to: Config())
        XCTAssertEqual(config.bar?.layout?.left, [.workspaces])
        XCTAssertEqual(config.bar?.layout?.right, [.clock])
        XCTAssertEqual(config.bar?.position, "bottom")
    }

    func testCommandModuleOutputIsPlainTextOrWaybarJSON() {
        let def = BarCommandModule(id: "load", exec: "x").definition
        XCTAssertEqual(def.returnType, BarCommandModule.autoReturnType)
        XCTAssertEqual(WaybarWidgetParser.parse(stdout: "0.42\n", definition: def)?.text, "0.42")
        let json = WaybarWidgetParser.parse(stdout: #"{"text":"9%","tooltip":"Disk","class":"warning"}"#, definition: def)
        XCTAssertEqual(json?.text, "9%")
        XCTAssertEqual(json?.tooltip, "Disk")
        XCTAssertEqual(json?.tone, .warn)
        XCTAssertEqual(WaybarWidgetParser.parse(stdout: "{not json", definition: def)?.text, "{not json", "broken JSON shows as text")
        let plain = WaybarWidgetDefinition(name: "p", exec: "x")
        XCTAssertEqual(WaybarWidgetParser.parse(stdout: #"{"text":"a"}"#, definition: plain)?.text, #"{"text":"a"}"#,
                       "a Waybar custom module without return-type stays plain text, as in Waybar")
    }

    // MARK: Indicators

    func testBuiltInIndicatorsKeepTheBarsOrderAndOnlyShowWhileActive() {
        var state = BarIndicators.State()
        XCTAssertEqual(BarIndicators.builtIn(state).map(\.id), BarIndicators.order)
        XCTAssertEqual(BarIndicators.shown(builtIn: BarIndicators.builtIn(state), registered: [], items: nil, alwaysShow: false), [])
        state = BarIndicators.State(dictationListening: true, webMic: .mutedByDictation, hostRecording: true, hostRecordAction: "rec",
                                    agentLooking: true, doNotDisturb: true, stayAwake: true, reconnecting: true, scratchpadHidden: true)
        let shown = BarIndicators.shown(builtIn: BarIndicators.builtIn(state), registered: [], items: nil, alwaysShow: false)
        XCTAssertEqual(shown.map(\.id), BarIndicators.order)
        XCTAssertEqual(shown.map(\.accessibilityIdentifier).prefix(5), ["waybar-dictation-indicator", "waybar-web-mic-indicator",
            "waybar-host-recording-indicator", "waybar-agent-look-indicator", "waybar-dnd-indicator"], "the bar's existing identifiers")
        XCTAssertEqual(shown[0].tint, .err)
        XCTAssertEqual(shown[1].glyph, BarGlyph.micOff)
        XCTAssertEqual(shown[1].tint, .err)
        XCTAssertEqual(shown[2].action, "rec")
        XCTAssertNil(shown[3].action, "the agent eye is display-only")
        XCTAssertEqual(shown[6].dot, 4)
        XCTAssertEqual(shown[7].dot, 3)
        let live = BarIndicators.builtIn(BarIndicators.State(webMic: .live))[1]
        XCTAssertEqual(live.glyph, BarGlyph.mic)
        XCTAssertEqual(live.tint, .fg)
    }

    func testItemsPickAndOrderAndAlwaysShowDimsIdleOnes() {
        let builtIn = BarIndicators.builtIn(BarIndicators.State(doNotDisturb: true))
        let vpn = BarIndicator(id: "vpn", glyph: BarGlyph.lan, tint: .ok)
        let picked = BarIndicators.shown(builtIn: builtIn, registered: [vpn], items: ["vpn", "DND", "dictation", "nope"], alwaysShow: false)
        XCTAssertEqual(picked.map(\.id), ["vpn", "dnd"])
        let always = BarIndicators.shown(builtIn: builtIn, registered: [vpn], items: ["dictation", "dnd"], alwaysShow: true)
        XCTAssertEqual(always.map(\.id), ["dictation", "dnd"])
        XCTAssertEqual(always.map(\.tint), [.muted, .fg])
        let zoned = BarIndicator(id: "z", text: "Z", zone: .right)
        XCTAssertEqual(BarIndicators.shown(builtIn: [], registered: [vpn, zoned], items: nil, alwaysShow: false).map(\.id), ["vpn"],
                       "a widget registered into a zone is not in the cluster")
    }

    // MARK: Registry and the control route

    private func request(_ json: String) -> Result<BarWidgetRequest, ControlAction.Bad> {
        BarWidgetRequest.parse((try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:])
    }

    func testRegisterUpdateRemove() throws {
        var registry = BarWidgetRegistry()
        let add = try request(#"{"id": "vpn", "glyph": "lan", "tint": "ok", "tooltip": "VPN up", "action": "Themes"}"#).get()
        XCTAssertEqual(add.op, .register)
        XCTAssertEqual(try registry.apply(add).get(), BarIndicator(id: "vpn", glyph: BarGlyph.lan, tint: .ok, tooltip: "VPN up", action: "Themes"))
        let hide = try request(#"{"op": "update", "id": "VPN", "visible": false, "text": "off"}"#).get()
        let updated = try XCTUnwrap(try registry.apply(hide).get())
        XCTAssertFalse(updated.visible)
        XCTAssertEqual(updated.text, "off")
        XCTAssertEqual(updated.glyph, BarGlyph.lan, "update keeps what it does not name")
        XCTAssertEqual(registry.entries.count, 1)
        let zoned = try request(#"{"id": "cpu", "text": "12%", "zone": "centerEnd"}"#).get()
        _ = try registry.apply(zoned).get()
        XCTAssertEqual(registry.zoned(.centerEnd).map(\.id), ["cpu"])
        XCTAssertNil(try registry.apply(request(#"{"op": "remove", "id": "vpn"}"#).get()).get())
        XCTAssertEqual(registry.entries.map(\.id), ["cpu"])
        XCTAssertEqual(registry.apply(try request(#"{"op": "remove", "id": "vpn"}"#).get()), .failure(.unknown("vpn")))
        XCTAssertEqual(registry.apply(try request(#"{"op": "update", "id": "ghost", "text": "x"}"#).get()), .failure(.unknown("ghost")))
    }

    func testBuiltInIdsAreReservedAndTheRegistryIsBounded() throws {
        var registry = BarWidgetRegistry()
        let dnd = try request(#"{"id": "dnd", "glyph": "bell-off"}"#).get()
        XCTAssertEqual(registry.apply(dnd), .failure(.reserved("dnd")))
        XCTAssertEqual(BarWidgetRegistry.Failure.reserved("dnd").status, 409)
        for i in 0..<BarWidgetRegistry.maxEntries { _ = try registry.apply(request(#"{"id": "w\#(i)", "text": "x"}"#).get()).get() }
        XCTAssertEqual(registry.apply(try request(#"{"id": "one-more", "text": "x"}"#).get()), .failure(.full))
        XCTAssertNoThrow(try registry.apply(request(#"{"id": "w0", "text": "y"}"#).get()).get(), "replacing an existing id still works when full")
    }

    func testRequestValidation() {
        func message(_ json: String) -> String? { if case let .failure(bad) = request(json) { return bad.message }; return nil }
        XCTAssertEqual(message(#"{"glyph": "mic"}"#), "id is required")
        XCTAssertEqual(message(#"{"id": "a b", "glyph": "mic"}"#), "id must be 1 to 64 letters, digits, dot, dash or underscore")
        XCTAssertEqual(message(#"{"id": "a"}"#), "glyph or text is required")
        XCTAssertEqual(message(#"{"id": "a", "op": "zap"}"#), "op must be register, update or remove")
        XCTAssertEqual(message(#"{"id": "a", "glyph": "notaglyphname"}"#), "glyph must be a glyph name or one character")
        XCTAssertEqual(message(#"{"id": "a", "text": "x", "tint": "purple"}"#), "tint must be fg, muted, accent, ok, warn or err")
        XCTAssertEqual(message(#"{"id": "a", "text": "x", "zone": "middle"}"#), "zone must be left, centerBegin, center, centerEnd or right")
        XCTAssertNil(message(#"{"id": "a", "glyph": "★"}"#), "one literal character is a glyph")
        XCTAssertNil(message(#"{"op": "remove", "id": "a"}"#))
        XCTAssertEqual(try? request(#"{"id": "a", "text": "\#(String(repeating: "x", count: 99))"}"#).get().text?.count, 40)
    }

    func testControlRouteParsesBarWidget() {
        XCTAssertEqual(ControlRoute.find("/v1/bar/widget"), .barWidget)
        XCTAssertEqual(ControlRoute.barWidget.methods, ["POST"])
        XCTAssertEqual(ControlRoute.barWidget.access, .drive)
        let parsed = ControlAction.parse(.barWidget, query: "", body: Data(#"{"id":"vpn","glyph":"lan"}"#.utf8))
        XCTAssertEqual(parsed, .success(.barWidget(BarWidgetRequest(op: .register, id: "vpn", glyph: BarGlyph.lan))))
        if case let .failure(bad) = ControlAction.parse(.barWidget, query: "", body: Data("{}".utf8)) {
            XCTAssertEqual(bad.message, "id is required")
        } else { XCTFail("an empty body is refused") }
    }
}
