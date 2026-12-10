import CoreGraphics
import Foundation

/// A secondary click (two-finger click, right mouse button) in a web tile opens Omarchy's own popup menu instead of
/// Apple's context or edit menu. A page with its own menu (it handles `contextmenu` and calls `preventDefault()`, as a
/// chat's tab strip, a design tool or a custom menu do) keeps it, and OPad shows nothing.
enum WebContextMenu {
    static let handlerName = "opadContextMenu"

    /// What the click landed on, from `script` (CSS pixels relative to the visual viewport's layout).
    struct Hit: Equatable, Sendable {
        var editable = false
        /// A password field: nothing in it is copied or cut.
        var secret = false
        var selection = ""
        var link: String?
        var image: String?
        var clientX = 0.0, clientY = 0.0
        var viewportLeft = 0.0, viewportTop = 0.0, viewportWidth = 0.0
    }

    enum Item: String, CaseIterable, Sendable {
        case cut, copy, paste, selectAll, openLink, openInNewTile, copyLink
        case copyImage, openImageInNewTile, copyImageURL
        case back, forward, reload, copyPageURL

        var title: String {
            switch self {
            case .cut: return "Cut"
            case .copy: return "Copy"
            case .paste: return "Paste"
            case .selectAll: return "Select All"
            case .openLink: return "Open Link"
            case .openInNewTile: return "Open in New Tile"
            case .copyLink: return "Copy Link"
            case .copyImage: return "Copy Image"
            case .openImageInNewTile: return "Open Image in New Tile"
            case .copyImageURL: return "Copy Image Address"
            case .back: return "Back"
            case .forward: return "Forward"
            case .reload: return "Reload"
            case .copyPageURL: return "Copy Page URL"
            }
        }
    }

    /// The rows for a click: a link's own actions, an image's actions, then the edit actions for a text field or a
    /// selection; with none of those, the page's navigation (Back and Forward only when there is history that way).
    static func items(for hit: Hit, canGoBack: Bool, canGoForward: Bool, canPaste: Bool) -> [Item] {
        var items: [Item] = []
        if let link = hit.link, !link.isEmpty { items += [.openLink, .openInNewTile, .copyLink] }
        if let image = hit.image, !image.isEmpty {
            items.append(.copyImage)
            if openableLink(image) != nil {
                items += [.openImageInNewTile, .copyImageURL]
            }
        }
        let selected = !hit.selection.isEmpty && !hit.secret
        if hit.editable {
            if selected { items += [.cut, .copy] }
            if canPaste { items.append(.paste) }
            items.append(.selectAll)
        } else if selected {
            items += [.copy, .selectAll]
        }
        if items.isEmpty {
            if canGoBack { items.append(.back) }
            if canGoForward { items.append(.forward) }
            items += [.reload, .copyPageURL]
        }
        return items
    }

    /// Only links a tile may open: web addresses, never `javascript:` or `data:`.
    static func openableLink(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return url
    }

    static func parse(_ body: Any) -> Hit? {
        guard let dict = body as? [String: Any] else { return nil }
        func number(_ key: String) -> Double { (dict[key] as? NSNumber)?.doubleValue ?? 0 }
        let link = (dict["link"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let image = (dict["image"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Hit(editable: dict["editable"] as? Bool ?? false, secret: dict["secret"] as? Bool ?? false,
                   selection: String((dict["selection"] as? String ?? "").prefix(selectionLimit)),
                   link: link, image: image,
                   clientX: number("x"), clientY: number("y"), viewportLeft: number("ox"), viewportTop: number("oy"),
                   viewportWidth: number("w"))
    }

    static let selectionLimit = 100_000

    /// Where the click was in the web view's own points: the visual viewport spans the view's width.
    static func point(of hit: Hit, viewWidth: CGFloat) -> CGPoint {
        guard hit.viewportWidth > 0 else { return CGPoint(x: hit.clientX, y: hit.clientY) }
        let scale = Double(viewWidth) / hit.viewportWidth
        return CGPoint(x: (hit.clientX - hit.viewportLeft) * scale, y: (hit.clientY - hit.viewportTop) * scale)
    }

    /// How long after a secondary press Apple's edit menu is refused (it can follow the press by a moment).
    static let quietWindow: TimeInterval = 1.5

    static func quietsEditMenu(secondaryAt: TimeInterval?, now: TimeInterval, fromCommand: Bool) -> Bool {
        guard !fromCommand, let secondaryAt else { return false }
        let age = now - secondaryAt
        return age >= 0 && age < quietWindow
    }

    /// Runs in `WebConsole.world` (isolated from page scripts). Suppresses Apple's native iPadOS image/link callouts
    /// and synchronously cancels uncancelled trusted `contextmenu` events in bubble phase so iPadOS never pops its own
    /// menu over Omarchy's. Pages with custom context menus still call `preventDefault()` first and win cleanly.
    static let script = """
    (() => {
      if (window.__opadContextMenu) return;
      window.__opadContextMenu = true;
      let field = null;
      let lastImg = null;
      const injectCalloutQuiet = () => {
        if (document.getElementById('__opad_no_callout')) return;
        const st = document.createElement('style');
        st.id = '__opad_no_callout';
        st.textContent = 'img, a, picture, video { -webkit-touch-callout: none !important; }';
        (document.head || document.documentElement).appendChild(st);
      };
      if (document.documentElement) injectCalloutQuiet();
      else document.addEventListener('DOMContentLoaded', injectCalloutQuiet, { once: true });
      const fieldOf = (t) => {
        const f = t && t.closest && t.closest('input,textarea,[contenteditable]');
        if (!f) return null;
        if (f.isContentEditable) return f;
        if (f.disabled || f.readOnly) return null;
        if (f.tagName === 'TEXTAREA') return f;
        return /^(text|search|url|tel|email|password|number|)$/i.test(f.getAttribute('type') || '') ? f : null;
      };
      const selectionIn = (f) => {
        if (f && (f.tagName === 'INPUT' || f.tagName === 'TEXTAREA')) {
          try { return f.value.substring(f.selectionStart || 0, f.selectionEnd || 0); } catch (_) { return ''; }
        }
        return String(getSelection() || '');
      };
      const imageOf = (t) => {
        if (!t) return null;
        const direct = t.closest && t.closest('img');
        if (direct && (direct.currentSrc || direct.src)) return direct;
        const pic = t.closest && t.closest('picture');
        if (pic) {
          const inner = pic.querySelector('img');
          if (inner && (inner.currentSrc || inner.src)) return inner;
        }
        return null;
      };
      const hit = (e) => {
        if (!e || e.defaultPrevented) return null;
        const t = e.target && e.target.nodeType === 1 ? e.target : (e.target && e.target.parentElement);
        const a = t && t.closest && t.closest('a[href]');
        const img = imageOf(t);
        const f = fieldOf(t);
        field = f;
        lastImg = img;
        let x = e.clientX, y = e.clientY;
        try {
          if (window !== window.top && window.frameElement) {
            const fr = window.frameElement.getBoundingClientRect();
            x += fr.left; y += fr.top;
          }
        } catch (_) {}
        const vv = (window === window.top ? window.visualViewport : null) || window.visualViewport;
        return { x, y, ox: vv ? vv.offsetLeft : 0, oy: vv ? vv.offsetTop : 0,
                 w: vv ? vv.width : innerWidth, editable: !!f,
                 secret: !!(f && f.tagName === 'INPUT' && (f.getAttribute('type') || '').toLowerCase() === 'password'),
                 selection: selectionIn(f).slice(0, \(selectionLimit)),
                 link: a ? a.href : '',
                 image: img ? (img.currentSrc || img.src || '') : '' };
      };
      window.__opadContextHit = hit;
      window.__opadContextEdit = (action, text) => {
        const f = field;
        if (f && document.activeElement !== f) f.focus({ preventScroll: true });
        if (action === 'selectAll') {
          if (f && f.select) f.select();
          else if (f) { const r = document.createRange(); r.selectNodeContents(f); const s = getSelection(); s.removeAllRanges(); s.addRange(r); }
          else document.execCommand('selectAll');
          return true;
        }
        if (!f) return false;
        if (action === 'cut') return document.execCommand('delete');
        if (action === 'paste') return document.execCommand('insertText', false, text || '');
        return false;
      };
      window.__opadContextImageDataURL = async (src) => {
        const img = lastImg;
        if (img && img.complete && img.naturalWidth > 0 && img.naturalHeight > 0) {
          try {
            const c = document.createElement('canvas');
            c.width = img.naturalWidth; c.height = img.naturalHeight;
            c.getContext('2d').drawImage(img, 0, 0);
            const url = c.toDataURL('image/png');
            if (url && url.startsWith('data:image/')) return url;
          } catch (_) {}
        }
        const target = src || (img && (img.currentSrc || img.src));
        if (!target) return null;
        if (target.startsWith('data:image/')) return target;
        try {
          const resp = await fetch(target, { credentials: 'include' });
          if (!resp.ok) return null;
          const blob = await resp.blob();
          return await new Promise((resolve) => {
            const fr = new FileReader();
            fr.onload = () => resolve(typeof fr.result === 'string' ? fr.result : null);
            fr.onerror = () => resolve(null);
            fr.readAsDataURL(blob);
          });
        } catch (_) { return null; }
      };
      const installBubble = () => {
        window.addEventListener('contextmenu', (e) => {
          if (!e.isTrusted || e.defaultPrevented) return;
          const h = hit(e);
          e.preventDefault();
          if (h) window.webkit.messageHandlers.\(handlerName).postMessage(h);
        }, false);
      };
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', installBubble, { once: true });
      } else {
        installBubble();
      }
    })();
    """
}
