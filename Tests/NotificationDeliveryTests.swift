import XCTest

/// Omarchy 4.6 notifications: who gets through quiet, how long a card stays, decks, dedupe, replace-in-place,
/// one-time codes, kitty OSC 99, the web shim's messages and `POST /v1/notify`.
final class NotificationDeliveryTests: XCTestCase {
    private func app(_ title: String, app: String? = "chat.example", body: String? = nil, urgency: NotificationUrgency = .normal,
                     source: String? = nil, groupKey: String? = nil, replaceKey: String? = nil,
                     at date: Date = Date()) -> ToastNotification {
        ToastNotification(title: title, body: body, replaceKey: replaceKey, createdAt: date, app: app, urgency: urgency,
                          groupKey: groupKey, source: source)
    }

    func testQuietLetsOnlyActionsCriticalScriptsAndCodesThrough() {
        let action = app("Update ready", app: NotificationDelivery.omarchyAction)
        let critical = app("Battery low", app: NotificationDelivery.notifySend, urgency: .critical)
        let script = app("Backup done", app: NotificationDelivery.notifySend)
        let code = { () -> ToastNotification in var n = self.app("Sign in"); n.code = "482913"; return n }()
        let chat = app("New message", urgency: .critical)
        let shell = ToastNotification(title: "Layout: tiling")

        for n in [action, critical, code] {
            XCTAssertNil(NotificationDelivery.quietReason(n, doNotDisturb: true, fullscreen: true), n.title)
        }
        XCTAssertEqual(NotificationDelivery.quietReason(script, doNotDisturb: true, fullscreen: false), "dnd")
        XCTAssertEqual(NotificationDelivery.quietReason(chat, doNotDisturb: false, fullscreen: true), "fullscreen",
                       "an app's own critical urgency does not get it through")
        XCTAssertNil(NotificationDelivery.quietReason(chat, doNotDisturb: false, fullscreen: false))
        XCTAssertEqual(NotificationDelivery.quietReason(shell, doNotDisturb: true, fullscreen: false), "dnd")
        XCTAssertNil(NotificationDelivery.quietReason(shell, doNotDisturb: false, fullscreen: true),
                     "the shell's own notices still show over a fullscreen window")
    }

    func testLifetimesFollowUrgencyAndClampTheRequest() {
        XCTAssertEqual(NotificationDelivery.lifetimeMs(urgency: .low, sticky: false, requestedMs: nil), 5000)
        XCTAssertEqual(NotificationDelivery.lifetimeMs(urgency: .normal, sticky: false, requestedMs: nil), 8000)
        XCTAssertEqual(NotificationDelivery.lifetimeMs(urgency: .critical, sticky: false, requestedMs: 3000), 0)
        XCTAssertEqual(NotificationDelivery.lifetimeMs(urgency: .normal, sticky: true, requestedMs: nil), 0)
        XCTAssertEqual(NotificationDelivery.lifetimeMs(urgency: .normal, sticky: false, requestedMs: 2000), 8000, "never shorter than the base")
        XCTAssertEqual(NotificationDelivery.lifetimeMs(urgency: .normal, sticky: false, requestedMs: 12000), 12000)
        XCTAssertEqual(NotificationDelivery.lifetimeMs(urgency: .low, sticky: false, requestedMs: 90000), 30000, "never past the max")
    }

    func testCardsFromOneSourceDeckNewestFirstAndAtMostThreeDecksShow() {
        var stack = NotificationStackState()
        let t0 = Date()
        for i in 0..<4 { XCTAssertTrue(stack.post(app("chat \(i)", source: "tile-a", at: t0.addingTimeInterval(Double(i))))) }
        XCTAssertTrue(stack.post(app("mail", app: "mail.example", source: "tile-b", at: t0.addingTimeInterval(5))))
        let decks = NotificationDeckLayout.decks(stack.visible)
        XCTAssertEqual(decks.map { $0.cards.count }, [1, 4])
        XCTAssertEqual(decks[1].cards.map(\.title), ["chat 3", "chat 2", "chat 1", "chat 0"])

        XCTAssertTrue(stack.post(app("a", app: "x.example", at: t0.addingTimeInterval(6))))
        XCTAssertTrue(stack.post(app("b", app: "y.example", at: t0.addingTimeInterval(7))))
        XCTAssertEqual(NotificationDeckLayout.decks(stack.visible).map(\.key), ["y.example", "x.example", "tile-b"],
                       "the oldest deck goes when a fourth one arrives")

        var grouped = NotificationStackState()
        XCTAssertTrue(grouped.post(app("build 1", source: "tile-a", groupKey: "ci", at: t0)))
        XCTAssertTrue(grouped.post(app("build 2", source: "tile-b", groupKey: "ci", at: t0.addingTimeInterval(1))))
        XCTAssertEqual(NotificationDeckLayout.decks(grouped.visible).count, 1, "the group key wins over the source")
    }

    func testCollapsedDeckPeeksShrinksAndFades() {
        XCTAssertEqual(NotificationDeckLayout.collapsed(0), .init(offset: 0, scale: 1, opacity: 1))
        let second = NotificationDeckLayout.collapsed(1)
        XCTAssertEqual(second.offset, 10)
        XCTAssertEqual(second.scale, 0.965, accuracy: 0.0001)
        XCTAssertEqual(second.opacity, 0.55, accuracy: 0.0001)
        XCTAssertEqual(NotificationDeckLayout.collapsed(3).offset, 30)
        XCTAssertEqual(NotificationDeckLayout.collapsed(4).opacity, 0, "past three behind, cards are hidden")
        XCTAssertEqual(NotificationDeckLayout.collapsedTail(1), 0)
        XCTAssertEqual(NotificationDeckLayout.collapsedTail(9), 30)
        XCTAssertEqual(NotificationDeckLayout.width(), 380)
        XCTAssertEqual(NotificationDeckLayout.width(1000), 560)
        XCTAssertEqual(NotificationDeckLayout.width(10), 160)
    }

    func testTheSameNotificationWithinTwoSecondsIsOne() {
        var stack = NotificationStackState()
        let t0 = Date()
        XCTAssertEqual(stack.deliver(app("Ping", body: "hi", source: "tile-a", at: t0)).shownID != nil, true)
        XCTAssertEqual(stack.deliver(app("Ping", body: "hi", source: "tile-a", at: t0.addingTimeInterval(1.5))), .duplicate)
        XCTAssertNotNil(stack.deliver(app("Ping", body: "hi", source: "tile-b", at: t0.addingTimeInterval(1.6))).shownID,
                        "another source is another notification")
        XCTAssertNotNil(stack.deliver(app("Ping", body: "hi", source: "tile-a", at: t0.addingTimeInterval(3))).shownID)
        XCTAssertEqual(stack.history.count, 3)
    }

    func testReplaceUpdatesTheCardInPlace() {
        var stack = NotificationStackState()
        let t0 = Date()
        stack.post(app("Download 10%", source: "s", replaceKey: "dl", at: t0))
        stack.post(app("Other", app: "other.example", at: t0.addingTimeInterval(1)))
        let id = stack.visible[1].id
        XCTAssertEqual(stack.deliver(app("Download 60%", source: "s", replaceKey: "dl", at: t0.addingTimeInterval(2))), .replaced(id))
        XCTAssertEqual(stack.visible.map(\.title), ["Other", "Download 60%"], "same spot, same id")
        XCTAssertEqual(stack.visible[1].id, id)
        XCTAssertEqual(stack.history.filter { $0.replaceKey == "dl" }.count, 1)
    }

    func testTransientAndPrivateNotificationsSkipTheHistory() {
        var stack = NotificationStackState()
        var transient = app("Volume 40%")
        transient.transient = true
        var hidden = app("Secret chat", app: "web")
        hidden.isPrivate = true
        XCTAssertTrue(stack.post(transient))
        XCTAssertTrue(stack.post(hidden))
        XCTAssertEqual(stack.visible.count, 2)
        XCTAssertTrue(stack.history.isEmpty)
    }

    func testDoNotDisturbHoldsAppsButNotCodesOrActions() {
        var stack = NotificationStackState(doNotDisturb: true)
        XCTAssertEqual(stack.deliver(app("New message")), .quiet("dnd"))
        var code = app("Your code", body: "Use 482913 to sign in")
        code.code = OneTimeCode.detect(title: code.title, body: code.body)
        XCTAssertNotNil(stack.deliver(code).shownID)
        XCTAssertNotNil(stack.deliver(app("Restart to update", app: NotificationDelivery.omarchyAction)).shownID)
        XCTAssertEqual(stack.deliver(app("Movie night", app: "cal.example"), fullscreen: false), .quiet("dnd"))
        var open = NotificationStackState()
        XCTAssertEqual(open.deliver(app("Movie night", app: "cal.example"), fullscreen: true), .quiet("fullscreen"))
        XCTAssertEqual(open.history.count, 1, "a held notification is still in the history")
    }

    func testOneTimeCodesAreFoundOnlyBesideACodeWord() {
        XCTAssertEqual(OneTimeCode.detect("Your verification code is 482913"), "482913")
        XCTAssertEqual(OneTimeCode.detect("G-551234 is your Google verification code."), "551234")
        XCTAssertEqual(OneTimeCode.detect("Sign-in code: 482 913"), "482913")
        XCTAssertEqual(OneTimeCode.detect(title: "Bank", body: "Your one-time passcode is 7731. Do not share it."), "7731")
        XCTAssertNil(OneTimeCode.detect("Meeting moved to 2026, room 4410"))
        XCTAssertNil(OneTimeCode.detect("Your order 12345678 has shipped"))
        XCTAssertNil(OneTimeCode.detect("Code review due in 2025"), "a year is not a code")
    }

    func testCountdownHoldsAndPicksUpWhereItStopped() {
        let t0 = Date()
        var countdown = NotificationCountdown(total: 8, start: t0)
        XCTAssertEqual(countdown.left(at: t0.addingTimeInterval(3)), 5, accuracy: 0.001)
        countdown.pause(at: t0.addingTimeInterval(3))
        XCTAssertTrue(countdown.isPaused)
        XCTAssertEqual(countdown.left(at: t0.addingTimeInterval(60)), 5, accuracy: 0.001)
        countdown.resume(at: t0.addingTimeInterval(60))
        XCTAssertEqual(countdown.left(at: t0.addingTimeInterval(62)), 3, accuracy: 0.001)
        XCTAssertEqual(countdown.fraction(at: t0.addingTimeInterval(62)), 3.0 / 8, accuracy: 0.001)
        XCTAssertEqual(countdown.left(at: t0.addingTimeInterval(100)), 0)
    }

    func testKittyOSC99TitleBodyChunksUrgencyAndBase64() {
        var scanner = TerminalNotificationScanner()
        XCTAssertEqual(scanner.feed(Array("\u{1b}]99;;Build finished\u{1b}\\".utf8)), [TerminalNotificationEvent(title: "Build finished")])

        XCTAssertTrue(scanner.feed(Array("\u{1b}]99;i=1:d=0:u=2;Deploy\u{07}".utf8)).isEmpty)
        let done = scanner.feed(Array("\u{1b}]99;i=1:p=body;All hosts updated\u{07}".utf8))
        XCTAssertEqual(done, [TerminalNotificationEvent(title: "Deploy", body: "All hosts updated", urgency: .critical, id: "1")])

        let encoded = Data("Tests passed".utf8).base64EncodedString()
        XCTAssertEqual(scanner.feed(Array("\u{1b}]99;e=1;\(encoded)\u{07}".utf8)).first?.title, "Tests passed")

        XCTAssertTrue(scanner.feed(Array("\u{1b}]99;i=2:p=icon;abc\u{07}".utf8)).isEmpty, "an icon alone is no notification")
        XCTAssertTrue(scanner.feed(Array("\u{1b}]99;i=3:p=?;\u{07}".utf8)).isEmpty, "a capability query is no notification")
        XCTAssertEqual(scanner.feed(Array("\u{1b}]9;still OSC 9\u{07}".utf8)).first?.title, "still OSC 9")
    }

    func testWebShimMessagesParse() {
        XCTAssertEqual(WebNotificationMessage.parse(["op": "show", "title": "Ada", "body": "lunch?", "tag": "thread-7", "sticky": false]),
                       WebNotificationMessage(op: .show, title: "Ada", body: "lunch?", tag: "thread-7"))
        XCTAssertEqual(WebNotificationMessage.parse(["op": "show", "title": "", "body": "only a body", "tag": ""]),
                       WebNotificationMessage(op: .show, title: "only a body", body: nil, tag: nil))
        XCTAssertEqual(WebNotificationMessage.parse(["op": "close", "tag": "thread-7"]),
                       WebNotificationMessage(op: .close, title: "", tag: "thread-7"))
        XCTAssertNil(WebNotificationMessage.parse(["op": "close", "tag": ""]))
        XCTAssertNil(WebNotificationMessage.parse(["op": "show", "title": "", "body": ""]))
        XCTAssertNil(WebNotificationMessage.parse("not an object"))
        XCTAssertEqual(WebNotificationMessage.appName(host: "WWW.Chat.Example"), "chat.example")
        XCTAssertEqual(WebNotificationMessage.appName(host: nil), "web")
        for needle in ["'granted'", "requestPermission", "showNotification", "opadNotify", "close()"] {
            XCTAssertTrue(WebNotificationMessage.shimScript.contains(needle), needle)
        }
    }

    func testNotifyRequestParsesTheNotifySendFields() throws {
        let full = try NotifyRequest.parse(["app": "backup", "summary": "Backup done", "body": "42 GB", "urgency": "critical",
                                            "sticky": true, "transient": true, "timeout": 12000, "replacesId": "b1",
                                            "groupKey": "jobs", "glyph": "*"]).get()
        XCTAssertEqual(full, NotifyRequest(app: "backup", summary: "Backup done", body: "42 GB", urgency: .critical, sticky: true,
                                           transient: true, timeoutMs: 12000, replacesId: "b1", groupKey: "jobs", glyph: "*"))
        XCTAssertEqual(try NotifyRequest.parse(["title": "Hi", "urgency": 0]).get().urgency, .low, "title stands in for summary")
        XCTAssertEqual(try NotifyRequest.parse(["summary": "Hi", "replacesId": 7]).get().replacesId, "7")
        func message(_ body: [String: Any]) -> String? {
            if case let .failure(bad) = NotifyRequest.parse(body) { return bad.message }
            return nil
        }
        XCTAssertEqual(message([:]), "summary is required")
        XCTAssertEqual(message(["summary": "x", "urgency": "loud"]), "urgency must be low, normal or critical (0, 1, 2)")
        XCTAssertEqual(message(["summary": "x", "timeout": -1]), "timeout must be milliseconds, 0 or more")
        XCTAssertEqual(message(["summary": "x", "glyph": "abc"]), "glyph must be one character")

        XCTAssertEqual(ControlRoute.find("/v1/notify"), .notify)
        XCTAssertEqual(ControlRoute.notify.methods, ["POST"])
        let sampleTile = UUID()
        let withJump = try NotifyRequest.parse([
            "summary": "Build finished",
            "body": "All tests green",
            "app": "Codex",
            "workspace": 2,
            "tile": sampleTile.uuidString,
        ]).get()
        XCTAssertEqual(withJump.workspace, 2)
        XCTAssertEqual(withJump.workspaceIndex, 1)
        XCTAssertEqual(withJump.tile, sampleTile)
        XCTAssertEqual(message(["summary": "x", "workspace": 0]), "workspace must be 1..9")
        XCTAssertEqual(message(["summary": "x", "workspace": 10]), "workspace must be 1..9")
        XCTAssertEqual(message(["summary": "x", "workspace": "nope"]), "workspace must be 1..9")
        XCTAssertEqual(message(["summary": "x", "tile": "not-a-uuid"]), "tile must be a valid UUID")

        XCTAssertEqual(ControlAction.parse(.notify, query: "", body: Data(#"{"summary":"Hi"}"#.utf8)),
                       .success(.notify(NotifyRequest(summary: "Hi"))))
    }

    func testAgentNotificationPolicyRoutingUrgentSuppressionAndMarkdownCondensation() {
        let codexTile = UUID()
        let siblingTile = UUID()

        // 1. Background workspace -> delivers, marks urgent, condenses markdown reply cleanly
        let mdReply = """
        ## Build Result
        ```swift
        let x = 1
        ```
        - Fixed **layout** in [Guide](https://example.com/guide) with `opad-ctl`
        """
        let bg = AgentNotificationPolicy.evaluate(
            agent: "Codex",
            event: .turnCompleted(summary: mdReply),
            tileWorkspace: 1,
            activeWorkspace: 0,
            focusedTileID: siblingTile,
            tileID: codexTile,
            hasActivePanel: false
        )
        XCTAssertTrue(bg.shouldNotify)
        XCTAssertTrue(bg.markUrgent)
        XCTAssertEqual(bg.title, "Codex finished")
        XCTAssertEqual(bg.kind, .confirmation)
        XCTAssertEqual(bg.body, "Build Result let x = 1 Fixed layout in Guide with opad-ctl")

        // Empty summary falls back to workspace number
        let fallback = AgentNotificationPolicy.evaluate(
            agent: "Codex",
            event: .turnCompleted(summary: "   \n```\n```\n"),
            tileWorkspace: 2,
            activeWorkspace: 0,
            focusedTileID: siblingTile,
            tileID: codexTile,
            hasActivePanel: false
        )
        XCTAssertEqual(fallback.body, "Ready on Workspace 3")

        // Long body truncates at maxLength with ellipsis
        let longBody = AgentNotificationPolicy.condenseBody(String(repeating: "word ", count: 40), maxLength: 40)
        XCTAssertEqual(longBody?.count, 40)
        XCTAssertTrue(longBody?.hasSuffix("…") == true)

        // 2. Unfocused sibling tile on same workspace -> delivers, NOT urgent
        let sibling = AgentNotificationPolicy.evaluate(
            agent: "Codex",
            event: .turnCompleted(summary: "Done"),
            tileWorkspace: 0,
            activeWorkspace: 0,
            focusedTileID: siblingTile,
            tileID: codexTile,
            hasActivePanel: false
        )
        XCTAssertTrue(sibling.shouldNotify)
        XCTAssertFalse(sibling.markUrgent)

        // 3. Actively focused agent tile with no panel -> SUPPRESSED
        let focused = AgentNotificationPolicy.evaluate(
            agent: "Codex",
            event: .turnCompleted(summary: "Done"),
            tileWorkspace: 0,
            activeWorkspace: 0,
            focusedTileID: codexTile,
            tileID: codexTile,
            hasActivePanel: false
        )
        XCTAssertFalse(focused.shouldNotify)
        XCTAssertFalse(focused.markUrgent)

        // 4. Actively focused agent tile covered by a panel -> delivers
        let underPanel = AgentNotificationPolicy.evaluate(
            agent: "Codex",
            event: .turnFailed(error: "Network timeout"),
            tileWorkspace: 0,
            activeWorkspace: 0,
            focusedTileID: codexTile,
            tileID: codexTile,
            hasActivePanel: true
        )
        XCTAssertTrue(underPanel.shouldNotify)
        XCTAssertFalse(underPanel.markUrgent)
        XCTAssertEqual(underPanel.kind, .error)
        XCTAssertEqual(underPanel.title, "Codex hit an error")
        XCTAssertEqual(underPanel.body, "Network timeout")

        // 5. User-cancelled turn -> ALWAYS suppressed (even on background workspace)
        let cancelled = AgentNotificationPolicy.evaluate(
            agent: "Codex",
            event: .turnCompleted(summary: "Partial"),
            tileWorkspace: 3,
            activeWorkspace: 0,
            focusedTileID: siblingTile,
            tileID: codexTile,
            hasActivePanel: false,
            wasCancelled: true
        )
        XCTAssertFalse(cancelled.shouldNotify)
        XCTAssertFalse(cancelled.markUrgent)

        // 6. Auth required -> warning kind + helpful copy
        let auth = AgentNotificationPolicy.evaluate(
            agent: "Codex",
            event: .needsAuth,
            tileWorkspace: 1,
            activeWorkspace: 0,
            focusedTileID: siblingTile,
            tileID: codexTile,
            hasActivePanel: false
        )
        XCTAssertTrue(auth.shouldNotify)
        XCTAssertTrue(auth.markUrgent)
        XCTAssertEqual(auth.kind, .warning)
        XCTAssertEqual(auth.title, "Codex needs sign-in")
        XCTAssertEqual(auth.body, "Open Codex to finish login")
    }
}
