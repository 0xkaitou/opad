import SwiftUI
import UIKit
import WebKit

/// Shows Omarchy's popup menu for a secondary click in a web tile (`WebContextMenu`) and runs what was picked.
@MainActor final class WebContextMenuPresenter {
    /// What the menu does beyond the page itself: open a link in a new tile, and note the load as the user's own.
    var openInNewTile: (URL) -> Void = { _ in }
    var userLoad: (URL) -> Void = { _ in }
    private(set) var host: UIView?
    private(set) var rows: [StockMenuRow] = []

    var isShowing: Bool { host != nil }

    /// Opens the menu for `hit` over `container` (the tile's browser view), anchored where the click landed in `web`.
    func show(_ hit: WebContextMenu.Hit, in web: WKWebView, over container: UIView, theme: Theme) {
        dismiss()
        let pasteboard = AppPasteboard.board
        let items = WebContextMenu.items(for: hit, canGoBack: web.canGoBack, canGoForward: web.canGoForward,
                                         canPaste: pasteboard.hasStrings)
        rows = items.map { item in
            StockMenuRow(item.title, id: item.rawValue) { [weak self, weak web] in
                guard let web else { return }
                self?.perform(item, hit: hit, in: web)
            }
        }
        let anchor = web.convert(WebContextMenu.point(of: hit, viewWidth: web.bounds.width), to: container)
        let layer = StockPopupLayer(theme: theme, anchor: anchor, stage: container.bounds, rows: rows) { [weak self] in
            self?.dismiss()
        }
        let hosting = UIHostingController(rootView: layer)
        hosting.view.backgroundColor = .clear
        hosting.view.frame = container.bounds
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hosting.view.accessibilityIdentifier = "web-context-menu"
        container.addSubview(hosting.view)
        host = hosting.view
    }

    func dismiss() {
        host?.removeFromSuperview()
        host = nil
        rows = []
    }

    func perform(_ item: WebContextMenu.Item, hit: WebContextMenu.Hit, in web: WKWebView) {
        let pasteboard = AppPasteboard.board
        switch item {
        case .copy:
            pasteboard.string = hit.selection
        case .cut:
            pasteboard.string = hit.selection
            edit("cut", in: web)
        case .paste:
            edit("paste", text: pasteboard.string ?? "", in: web)
        case .selectAll:
            edit("selectAll", in: web)
        case .openLink:
            guard let url = WebContextMenu.openableLink(hit.link) else { return }
            userLoad(url)
            web.load(URLRequest(url: url))
        case .openInNewTile:
            if let url = WebContextMenu.openableLink(hit.link) { openInNewTile(url) }
        case .copyLink:
            if let link = hit.link { pasteboard.string = link }
        case .copyImage:
            copyImage(src: hit.image, in: web)
        case .openImageInNewTile:
            if let url = WebContextMenu.openableLink(hit.image) { openInNewTile(url) }
        case .copyImageURL:
            if let image = hit.image { pasteboard.string = image }
        case .back:
            web.goBack()
        case .forward:
            web.goForward()
        case .reload:
            web.reload()
        case .copyPageURL:
            if let url = web.url?.absoluteString { pasteboard.string = url }
        }
    }

    private func edit(_ action: String, text: String = "", in web: WKWebView) {
        web.callAsyncJavaScript("return window.__opadContextEdit && window.__opadContextEdit(action, text);",
                                arguments: ["action": action, "text": text], in: nil, in: WebConsole.world,
                                completionHandler: nil)
    }

    private func copyImage(src: String?, in web: WKWebView) {
        Task { @MainActor in
            if let dataURL = try? await web.callAsyncJavaScript(
                "return window.__opadContextImageDataURL ? await window.__opadContextImageDataURL(src) : null;",
                arguments: ["src": src ?? ""], in: nil, contentWorld: WebConsole.world
            ) as? String, let comma = dataURL.firstIndex(of: ",") {
                let b64 = String(dataURL[dataURL.index(after: comma)...])
                if let data = Data(base64Encoded: b64), let img = UIImage(data: data) {
                    AppPasteboard.board.image = img
                    return
                }
            }
            if let url = WebContextMenu.openableLink(src),
               let (data, _) = try? await URLSession.shared.data(from: url),
               let img = UIImage(data: data) {
                AppPasteboard.board.image = img
            } else if let src, !src.isEmpty {
                AppPasteboard.board.string = src
            }
        }
    }
}
