import UIKit
import WebKit

/// The `opadNotify` handler: a page's notification shim asks it, and it answers with the site's permission.
/// Only a tile's top-level page counts (a frame inside it, such as an ad, never notifies), and a site with no choice
/// yet is asked to Allow or Block first (`WebNotificationPolicy`); the choice is remembered per origin.
@MainActor final class WebNotificationBridge: NSObject, WKScriptMessageHandlerWithReply {
    /// Shows or closes a notification the policy let through, with the host it came from.
    var deliver: (WebNotificationMessage, String?) -> Void
    let store: WebNotificationPermissionStore
    let prompter: WebNotificationPrompter

    init(store: WebNotificationPermissionStore = .shared, prompter: WebNotificationPrompter = .shared,
         deliver: @escaping (WebNotificationMessage, String?) -> Void) {
        self.store = store
        self.prompter = prompter
        self.deliver = deliver
    }

    static func originKey(_ origin: WKSecurityOrigin) -> String? {
        WebMediaPermissionStore.originKey(scheme: origin.protocol, host: origin.host, port: origin.port)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let parsed = WebNotificationMessage.parse(message.body) else { replyHandler(nil, nil); return }
        let origin = Self.originKey(message.frameInfo.securityOrigin)
        let host = message.frameInfo.securityOrigin.host
        handle(parsed, isMainFrame: message.frameInfo.isMainFrame, origin: origin,
               host: host.isEmpty ? message.webView?.url?.host : host) { replyHandler($0, nil) }
    }

    /// Runs one shim message and answers the page with its permission state afterwards.
    func handle(_ message: WebNotificationMessage, isMainFrame: Bool, origin: String?, host: String?,
                reply: @escaping (String) -> Void) {
        let stored = origin.flatMap { store.decision(origin: $0) }
        switch WebNotificationPolicy.verdict(for: message.op, isMainFrame: isMainFrame, origin: origin, stored: stored) {
        case .deliver:
            if message.op == .show || message.op == .close { deliver(message, host) }
            reply(WebNotificationPolicy.pageState(stored))
        case .drop:
            reply(isMainFrame ? WebNotificationPolicy.pageState(stored) : "denied")
        case .ask:
            guard let origin else { reply("default"); return }
            prompter.ask(origin: origin) { [weak self] decision in
                guard let self else { return }
                if let decision { self.store.setDecision(origin: origin, decision: decision) }
                if decision == .allow, message.op == .show { self.deliver(message, host) }
                reply(WebNotificationPolicy.pageState(decision))
            }
        }
    }
}

/// Asks "Allow <site> to show notifications?" once per site at a time; every waiter for that site gets the one answer
/// (nil when no prompt could be shown, which leaves the site undecided).
@MainActor final class WebNotificationPrompter {
    static let shared = WebNotificationPrompter()
    /// Replaces the alert (tests); answers with the user's choice.
    var present: ((String, @escaping (WebMediaDecision?) -> Void) -> Void)?
    private var waiting: [String: [(WebMediaDecision?) -> Void]] = [:]
    /// Notifications that pile up behind one prompt are capped; the rest answer at once, undecided.
    static let maxWaiters = 8

    func ask(origin: String, done: @escaping (WebMediaDecision?) -> Void) {
        if var list = waiting[origin] {
            guard list.count < Self.maxWaiters else { done(nil); return }
            list.append(done)
            waiting[origin] = list
            return
        }
        waiting[origin] = [done]
        let finish: (WebMediaDecision?) -> Void = { [weak self] decision in
            guard let self, let list = self.waiting.removeValue(forKey: origin) else { return }
            list.forEach { $0(decision) }
        }
        if let present { present(origin, finish); return }
        guard let top = Self.topController() else { finish(nil); return }
        let host = WebMediaPermissionStore.displayHost(origin)
        let alert = UIAlertController(title: "Allow \(host) to show notifications?",
                                      message: "OPad remembers this for the site. Reset it from Settings › Browser.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Allow", style: .default) { _ in finish(.allow) })
        alert.addAction(UIAlertAction(title: "Block", style: .cancel) { _ in finish(.deny) })
        top.present(alert, animated: true)
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
