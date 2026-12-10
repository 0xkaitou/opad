import UIKit
import WebKit

/// Asks once per site before a page may use the microphone or camera, one prompt at a time. Remembered choices
/// answer at once; every request is replied to exactly once, even when a prompt cannot be shown.
@MainActor
final class WebMediaPrompter {
    static let shared = WebMediaPrompter()
    private var queue: [() -> Void] = []
    private var showing = false

    static func originKey(_ origin: WKSecurityOrigin) -> String? {
        WebMediaPermissionStore.originKey(scheme: origin.protocol, host: origin.host, port: origin.port)
    }
    static func kind(_ type: WKMediaCaptureType) -> WebMediaKind {
        switch type {
        case .camera: return .camera
        case .microphone: return .microphone
        default: return .microphoneAndCamera
        }
    }

    func request(origin: WKSecurityOrigin, type: WKMediaCaptureType, store: WebMediaPermissionStore = .shared,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let key = Self.originKey(origin), kind = Self.kind(type)
        let resolver = WebMediaRequestResolver(store: store)
        let step: () -> Void = { [weak self] in
            resolver.resolve(origin: key, kind: kind, ask: { done in
                self?.present(host: key.map(WebMediaPermissionStore.displayHost) ?? origin.host, kind: kind, done: done)
            }, reply: { granted in
                decisionHandler(granted ? .grant : .deny)
                self?.finished()
            })
        }
        // A remembered answer must not wait behind a prompt for something else.
        if let key, store.decision(origin: key, kind: kind) != nil { step(); return }
        queue.append(step)
        pump()
    }

    private func pump() {
        guard !showing, !queue.isEmpty else { return }
        showing = true
        queue.removeFirst()()
    }
    private func finished() {
        showing = false
        pump()
    }

    private func present(host: String, kind: WebMediaKind, done: @escaping (WebMediaChoice) -> Void) {
        guard let top = Self.topController() else { done(.deny); return }
        let alert = UIAlertController(title: "Allow \(host) to use your \(kind.label)?",
                                      message: "“Always Allow” remembers this for the site; Reset it from the Shields panel or Settings.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Always Allow", style: .default) { _ in done(.always) })
        alert.addAction(UIAlertAction(title: "Allow Once", style: .default) { _ in done(.once) })
        alert.addAction(UIAlertAction(title: "Don’t Allow", style: .cancel) { _ in done(.deny) })
        top.present(alert, animated: true)
    }

    private static func topController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
