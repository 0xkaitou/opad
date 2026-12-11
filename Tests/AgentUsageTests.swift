import XCTest
import Foundation

/// The Omarchy 4.6 agent usage files: lenient parsing, formatting, tone and when the bar pill shows.
final class AgentUsageTests: XCTestCase {
    static let claude = #"""
    {"id":"claude","name":"Claude","email":"person@example.com","accountName":"Person","updatedAt":"2026-12-08T18:00:00.000Z",
     "ready":true,"hasLocalStats":true,"tierLabel":"Max","usageStatusText":"Healthy",
     "limits":[{"label":"5h","title":"Session","percent":34,"resetsAt":"2026-12-08T20:14:00Z"},
               {"label":"7d","percent":91.6,"resetsAt":"2026-12-11T18:00:00Z"}],
     "limitsStale":false,"todayPrompts":42,"todaySessions":3,"todayTotalTokens":1234567,"totalPrompts":900,"totalSessions":80,
     "recentDays":[{"date":"2026-12-07","messageCount":120},{"date":"2026-12-08","messageCount":42}],
     "modelUsage":{"opus":{"tokens":10},"sonnet":{"tokens":5}},"balance":12.5}
    """#
    static let codex = #"""
    {"id":"codex","name":"Codex","ready":false,"hasLocalStats":true,"limits":[],"todayPrompts":"7","todayTotalTokens":34500}
    """#
    static let idle = #"{"id":"gemini","name":"Gemini","ready":false,"hasLocalStats":false,"limits":[]}"#

    static func output(_ files: [String]) -> String {
        files.map { "\n" + AgentUsage.marker + "\n" + $0 }.joined()
    }

    func testParsesEveryKnownFieldAndDropsAccountIdentity() throws {
        let agents = AgentUsage.parse(Self.output([Self.claude]))
        let a = try XCTUnwrap(agents.first)
        XCTAssertEqual(a.id, "claude"); XCTAssertEqual(a.name, "Claude")
        XCTAssertTrue(a.ready); XCTAssertTrue(a.hasLocalStats); XCTAssertTrue(a.isActive)
        XCTAssertEqual(a.tierLabel, "Max"); XCTAssertEqual(a.usageStatusText, "Healthy")
        XCTAssertEqual(a.limits.count, 2)
        XCTAssertEqual(a.limits[0].label, "5h"); XCTAssertEqual(a.limits[0].title, "Session"); XCTAssertEqual(a.limits[0].percent, 34)
        XCTAssertNotNil(a.limits[0].resetsAt)
        XCTAssertEqual(a.todayPrompts, 42); XCTAssertEqual(a.todaySessions, 3); XCTAssertEqual(a.todayTotalTokens, 1_234_567)
        XCTAssertEqual(a.totalPrompts, 900); XCTAssertEqual(a.totalSessions, 80)
        XCTAssertEqual(a.recentDays, [.init(date: "2026-12-07", messageCount: 120), .init(date: "2026-12-08", messageCount: 42)])
        XCTAssertEqual(a.models, ["opus", "sonnet"])
        XCTAssertEqual(a.balance, "12.50")
        XCTAssertNotNil(a.updatedAt)
        // The account's email and name are never decoded, so nothing derived from the agent carries them.
        let mirror = String(describing: a)
        XCTAssertFalse(mirror.contains("person@example.com")); XCTAssertFalse(mirror.contains("Person\""))
        XCTAssertFalse(Mirror(reflecting: a).children.contains { ["email", "accountName"].contains($0.label ?? "") })
    }

    func testActiveRuleAndOrdering() {
        let agents = AgentUsage.parse(Self.output([Self.idle, Self.codex, Self.claude]))
        XCTAssertEqual(agents.map(\.id), ["claude", "codex", "gemini"], "active first, then by name")
        XCTAssertEqual(agents.map(\.isActive), [true, true, false])
        var limitOnly = AgentUsage.Agent(id: "x", name: "X")
        XCTAssertFalse(limitOnly.isActive)
        limitOnly.limits = [.init(label: "5h", percent: 1)]
        XCTAssertTrue(limitOnly.isActive, "a reported limit alone makes it active")
        XCTAssertEqual(agents[1].todayPrompts, 7, "numbers written as text still count")
    }

    func testBadFilesAreSkippedNotFatal() {
        let out = Self.output(["not json", "{\"name\":\"\"}", "[1,2]", Self.codex, Self.codex, "{\"id\":\"claude\",\"limits\":[{\"percent\":\"x\"},{\"label\":\"5h\",\"percent\":250}]}"])
        let agents = AgentUsage.parse(out)
        XCTAssertEqual(agents.map(\.id), ["claude", "codex"], "junk dropped, a duplicate id kept once")
        XCTAssertEqual(agents[0].limits.map(\.percent), [0, 100], "percent clamped to 0-100")
        XCTAssertEqual(agents[0].name, "claude", "a missing name falls back to the id")
        XCTAssertTrue(AgentUsage.parse("").isEmpty)
    }

    func testTokenFormatting() {
        XCTAssertEqual(AgentUsage.tokens(0), "0")
        XCTAssertEqual(AgentUsage.tokens(950), "950")
        XCTAssertEqual(AgentUsage.tokens(1_000), "1K")
        XCTAssertEqual(AgentUsage.tokens(12_345), "12.3K")
        XCTAssertEqual(AgentUsage.tokens(345_000), "345K")
        XCTAssertEqual(AgentUsage.tokens(1_234_567), "1.2M")
        XCTAssertEqual(AgentUsage.tokens(3_400_000_000), "3.4B")
        XCTAssertEqual(AgentUsage.tokens(-5), "0")
    }

    func testCountdowns() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(AgentUsage.countdown(to: now.addingTimeInterval(2 * 3600 + 14 * 60), now: now), "2h 14m")
        XCTAssertEqual(AgentUsage.countdown(to: now.addingTimeInterval(45 * 60), now: now), "45m")
        XCTAssertEqual(AgentUsage.countdown(to: now.addingTimeInterval(30), now: now), "1m")
        XCTAssertEqual(AgentUsage.countdown(to: now.addingTimeInterval(3 * 3600), now: now), "3h")
        XCTAssertEqual(AgentUsage.countdown(to: now.addingTimeInterval(3 * 86400 + 4 * 3600), now: now), "3d 4h")
        XCTAssertEqual(AgentUsage.countdown(to: now.addingTimeInterval(-60), now: now), "now")
    }

    func testToneThresholds() {
        XCTAssertEqual(AgentUsage.tone(74.9), .fg)
        XCTAssertEqual(AgentUsage.tone(75), .warn)
        XCTAssertEqual(AgentUsage.tone(89.9), .warn)
        XCTAssertEqual(AgentUsage.tone(90), .err)
        let agents = AgentUsage.parse(Self.output([Self.claude]))
        XCTAssertEqual(agents[0].tone, .err, "the fullest limit sets the tone")
        XCTAssertEqual(agents[0].limits[0].tone, .fg)
    }

    func testLimitLineAndTodayLine() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-08T18:00:00Z"))
        let a = AgentUsage.parse(Self.output([Self.claude]))[0]
        XCTAssertEqual(AgentUsage.limitLine(a.limits[0], now: now), "5h · 34% · resets 2h 14m")
        XCTAssertEqual(AgentUsage.limitLine(a.limits[1], now: now), "7d · 92% · resets 3d")
        XCTAssertEqual(AgentUsage.limitLine(.init(label: "", title: "Weekly", percent: 5)), "Weekly · 5%")
        XCTAssertEqual(AgentUsage.todayLine(a), "42 prompts · 1.2M tokens")
        var one = AgentUsage.Agent(id: "x", name: "X"); one.todayPrompts = 1
        XCTAssertEqual(AgentUsage.todayLine(one), "1 prompt · 0 tokens")
    }

    func testSummaryAndPillText() {
        let agents = AgentUsage.parse(Self.output([Self.claude, Self.codex, Self.idle]))
        let s = AgentUsage.summary(agents)
        XCTAssertEqual(s.todayTokens, 1_234_567 + 34_500)
        XCTAssertEqual(s.todayPrompts, 49)
        XCTAssertEqual(s.activeAgents, 2)
        XCTAssertEqual(s.peakPercent ?? 0, 91.6, accuracy: 0.01)
        XCTAssertEqual(s.tone, .err)
        XCTAssertEqual(AgentUsage.pillText(agents), "92%")
        XCTAssertEqual(AgentUsage.pillText(AgentUsage.parse(Self.output([Self.codex]))), "34.5K", "no limits: today's tokens")
        XCTAssertEqual(AgentUsage.pillText(AgentUsage.parse(Self.output([Self.idle]))), "")
    }

    func testPillShowsWhenActiveOrPlacedAndNeverWhenOff() {
        let active = AgentUsage.parse(Self.output([Self.codex]))
        let idle = AgentUsage.parse(Self.output([Self.idle]))
        XCTAssertTrue(AgentUsage.showsPill(enabled: true, placed: false, agents: active))
        XCTAssertFalse(AgentUsage.showsPill(enabled: true, placed: false, agents: idle))
        XCTAssertFalse(AgentUsage.showsPill(enabled: true, placed: false, agents: []))
        XCTAssertTrue(AgentUsage.showsPill(enabled: true, placed: true, agents: []))
        XCTAssertFalse(AgentUsage.showsPill(enabled: false, placed: true, agents: active))
    }

    func testShellJSONPlacesTheAgentsModule() {
        XCTAssertEqual(BarModule.parse("omarchy.agents"), .agents)
        XCTAssertEqual(BarModule.agents.id, AgentUsage.moduleID)
        XCTAssertEqual(BarModule.agents.json as? String, "omarchy.agents")
        let layout = BarZoneLayout.parse(["right": ["omarchy.agents", "omarchy.audio"]])
        XCTAssertTrue(layout?.all.contains(.agents) ?? false)
        XCTAssertFalse(BarZoneLayout.effective(nil).all.contains(.agents), "the stock layout doesn't place it")
    }

    func testFetchCommandReadsOnlyTheUsageFolderSafely() {
        let cmd = AgentUsage.fetchCommand
        XCTAssertTrue(cmd.contains(".local/state/omarchy/agents/usage"))
        XCTAssertTrue(cmd.contains("[ ! -L \"$f\" ]"), "symlinks skipped")
        XCTAssertTrue(cmd.contains("head -c \(AgentUsage.maxFileBytes)"))
        XCTAssertTrue(cmd.contains(AgentUsage.marker))
        XCTAssertTrue(cmd.contains("-le \(AgentUsage.maxFiles)"))
        for forbidden in ["rm ", "curl", "wget", ">"] { XCTAssertFalse(cmd.replacingOccurrences(of: "\\n", with: "").contains(forbidden), forbidden) }
    }

    func testMenuOffersTheAgentsPillToggle() {
        var ctx = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true, animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false, scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo, fontSizeDelta: 0, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        func item(_ ctx: OmarchyMenuContext) -> OmarchyMenuItem? {
            func find(_ items: [OmarchyMenuItem]) -> OmarchyMenuItem? {
                for i in items { if i.id == "appearance.style.bar.agents" { return i }; if let f = find(i.children ?? []) { return f } }
                return nil
            }
            return find([OmarchyMenuCatalog.buildRoot(context: ctx)])
        }
        XCTAssertEqual(item(ctx)?.checked, true)
        XCTAssertEqual(item(ctx)?.action, .toggleAgentsPill)
        ctx.agentsPillEnabled = false
        XCTAssertEqual(item(ctx)?.checked, false)
    }

    func testFractionalOmarchy46PercentsScaleToZeroThroughHundred() {
        let out = "\n" + AgentUsage.marker + "\n" + #"""
        {"id":"claude","name":"Claude","ready":true,"tierLabel":"Max 20x",
         "limits":[{"label":"Weekly (7-day)","percent":0.91},{"label":"Session","percent":0.078},{"label":"Maxed","percent":1.0}]}
        """#
        let agents = AgentUsage.parse(out)
        XCTAssertEqual(agents.count, 1)
        XCTAssertEqual(agents[0].limits.map(\.percent), [91.0, 7.8, 100.0])
        XCTAssertEqual(agents[0].limits[0].tone, .err)
        XCTAssertEqual(agents[0].limits[1].tone, .fg)
        XCTAssertEqual(AgentUsage.pillText(agents), "100%")
    }

    func testUnconnectedWaitingForAuthAgentsAreHiddenFromPanelAndSummary() {
        let connectedClaude = #"""
        {"id":"claude","name":"Claude","ready":true,"hasLocalStats":true,"tierLabel":"Max 20x","usageStatusText":"","authHelpText":"",
         "limits":[{"label":"Weekly (7-day)","percent":0.95}],"todayPrompts":40,"todayTotalTokens":18666583}
        """#
        let connectedAgy = #"""
        {"id":"agy","name":"Gemini","ready":true,"hasLocalStats":true,"usageStatusText":"","authHelpText":"",
         "limits":[{"label":"Session (5-hour)","percent":0.132},{"label":"Weekly (7-day)","percent":0.5111}],"todayPrompts":0,"todayTotalTokens":708335385}
        """#
        let unconnectedCodex = #"""
        {"id":"codex","name":"Codex","ready":true,"hasLocalStats":true,"usageStatusText":"Waiting for auth",
         "authHelpText":"Run `codex login` to authenticate.","limits":[],"todayPrompts":1,"todayTotalTokens":0}
        """#
        let unconnectedCursor = #"""
        {"id":"cursor","name":"Cursor","ready":true,"hasLocalStats":false,"usageStatusText":"Waiting for auth",
         "authHelpText":"Sign in or run `cursor-agent login`.","limits":[],"todayPrompts":0,"todayTotalTokens":0}
        """#
        let statusOnlyDisconnected = #"""
        {"id":"copilot","name":"Copilot","ready":true,"hasLocalStats":false,"usageStatusText":"Not signed in","limits":[]}
        """#

        let agents = AgentUsage.parse(Self.output([unconnectedCodex, unconnectedCursor, connectedClaude, connectedAgy, statusOnlyDisconnected]))
        let visible = agents.filter(\.isActive)
        XCTAssertEqual(visible.map(\.id), ["claude", "agy"])
        XCTAssertTrue(visible.allSatisfy(\.isConnected))

        let hidden = agents.filter { !$0.isActive }
        XCTAssertEqual(Set(hidden.map(\.id)), ["codex", "cursor", "copilot"])
        XCTAssertTrue(hidden.allSatisfy(\.needsAuth))

        let s = AgentUsage.summary(agents)
        XCTAssertEqual(s.activeAgents, 2)
        XCTAssertEqual(s.todayPrompts, 40)
        XCTAssertEqual(s.todayTokens, 18_666_583 + 708_335_385)

        // When ONLY unconnected agents exist, active list is empty and pill stays hidden unless placed
        let onlyUnconnected = AgentUsage.parse(Self.output([unconnectedCodex, unconnectedCursor]))
        XCTAssertTrue(onlyUnconnected.filter(\.isActive).isEmpty)
        XCTAssertFalse(AgentUsage.showsPill(enabled: true, placed: false, agents: onlyUnconnected))
    }

    func testWaybarAgentsIconShowsNoPercentageText() {
        XCTAssertFalse(AgentUsage.showsWaybarText, "Omarchy Waybar Agents icon must be icon-only (no trailing percentage label)")
        XCTAssertFalse(AgentUsage.glyph.isEmpty)
    }
}
