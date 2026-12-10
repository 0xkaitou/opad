import Foundation

/// Intercepts `<input type="file">` in OPad WebViews so attaching photos/files on sites like X.com opens
/// OPad's own Omarchy Folio picker (Camera Roll, Local files, SSH/SFTP hosts) with a System Picker fallback.
enum WebFilePicker {
    static let handlerName = "opadFilePicker"
    /// 48 MB per file for in-memory DataTransfer transfer; larger videos use the System Picker button.
    static let maxFileBytes = 48 * 1024 * 1024

    struct Request: Equatable, Sendable {
        var accept: String
        var multiple: Bool

        var wantsImagesOnly: Bool {
            let tokens = WebFilePicker.acceptTokens(accept)
            guard !tokens.isEmpty else { return false }
            return tokens.allSatisfy { $0.hasPrefix("image/") || [".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".heif", ".svg"].contains($0) }
        }
    }

    static func parse(_ body: Any) -> Request? {
        guard let dict = body as? [String: Any] else { return nil }
        let accept = (dict["accept"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let multiple = dict["multiple"] as? Bool ?? false
        return Request(accept: accept, multiple: multiple)
    }

    static func acceptTokens(_ accept: String) -> [String] {
        accept
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// Whether `filename` matches an HTML `<input accept="...">` list (empty or `*/*` matches everything).
    static func matches(filename: String, accept: String) -> Bool {
        let tokens = acceptTokens(accept)
        if tokens.isEmpty || tokens.contains("*/*") { return true }
        let ext = "." + (filename as NSString).pathExtension.lowercased()
        let mime = PhotosVirtualPath.mimeType(for: filename).lowercased()
        for token in tokens {
            if token == "*/*" { return true }
            if token.hasPrefix(".") {
                if ext == token { return true }
                // Camera Roll HEIC photos are auto-converted to JPEG on export.
                if (token == ".jpg" || token == ".jpeg") && (ext == ".heic" || ext == ".heif") { return true }
            } else if token.hasSuffix("/*") {
                let prefix = String(token.dropLast(1)) // e.g. "image/"
                if mime.hasPrefix(prefix) { return true }
            } else if mime == token {
                return true
            } else if token == "image/jpeg" && (ext == ".heic" || ext == ".heif") {
                return true
            }
        }
        return false
    }

    /// Page-world script intercepting `<input type="file">` clicks, `.click()`, and `.showPicker()`.
    static let script = """
    (() => {
      if (window.__opadFilePickerInstalled) return;
      Object.defineProperty(window, '__opadFilePickerInstalled', { value: true });

      const nativeBypass = new WeakSet();
      const origClick = HTMLInputElement.prototype.click;
      const origShowPicker = HTMLInputElement.prototype.showPicker;

      const ask = (payload) => {
        try {
          const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
          return h ? Promise.resolve(h.postMessage(payload)) : Promise.resolve({ action: 'system' });
        } catch (_) {
          return Promise.resolve({ action: 'system' });
        }
      };

      const applyFiles = (input, files) => {
        try {
          const dt = new DataTransfer();
          for (const f of files) {
            if (!f || !f.base64) continue;
            const raw = atob(f.base64);
            const bytes = new Uint8Array(raw.length);
            for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
            dt.items.add(new File([bytes], f.name || 'file', { type: f.mime || 'application/octet-stream' }));
          }
          if (dt.files.length === 0) return;
          input.files = dt.files;
          input.dispatchEvent(new Event('input', { bubbles: true }));
          input.dispatchEvent(new Event('change', { bubbles: true }));
        } catch (_) {}
      };

      const openPicker = (input) => {
        ask({ accept: input.accept || '', multiple: !!input.multiple }).then((res) => {
          if (!res || res.action === 'cancel') return;
          if (res.action === 'system') {
            nativeBypass.add(input);
            try { origClick.call(input); } finally { setTimeout(() => nativeBypass.delete(input), 100); }
            return;
          }
          if (res.action === 'files' && Array.isArray(res.files)) {
            applyFiles(input, res.files);
          }
        });
      };

      HTMLInputElement.prototype.click = function () {
        if ((this.type || '').toLowerCase() === 'file' && !nativeBypass.has(this)) {
          openPicker(this);
          return;
        }
        return origClick.apply(this, arguments);
      };

      if (typeof origShowPicker === 'function') {
        HTMLInputElement.prototype.showPicker = function () {
          if ((this.type || '').toLowerCase() === 'file' && !nativeBypass.has(this)) {
            openPicker(this);
            return;
          }
          return origShowPicker.apply(this, arguments);
        };
      }

      document.addEventListener('click', (e) => {
        let target = e.target;
        if (target && target.nodeType === 3) target = target.parentElement;
        let input = null;
        if (target && target.tagName === 'INPUT' && (target.type || '').toLowerCase() === 'file') {
          input = target;
        } else if (target && target.closest) {
          const label = target.closest('label');
          if (label && label.control && label.control.tagName === 'INPUT' && (label.control.type || '').toLowerCase() === 'file') {
            input = label.control;
          }
        }
        if (!input || nativeBypass.has(input)) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        openPicker(input);
      }, true);
    })();
    """
}
