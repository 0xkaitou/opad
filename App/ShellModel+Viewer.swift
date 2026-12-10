import Foundation
import UIKit

/// Opening files in a Viewer window: from Files ("Open in Window", Return on media or a PDF) or from another app.
extension WindowManager {
    var sharedFolder: URL { documents.appendingPathComponent("Shared", isDirectory: true) }

    /// A Viewer window on the local file at `path`.
    @discardableResult func openViewer(path: String) -> UUID? {
        guard ViewerMedia.of(FilePath.name(path)) != nil else {
            notice = "The Viewer shows images, video, audio and PDFs"
            return nil
        }
        return open(.viewer, ViewerAddress.address(for: path, documents: documents.path), overflow: true)
    }

    /// Points the Viewer tile `id` at another file (prev / next), so a relaunch resumes on it.
    func setViewerPath(_ path: String, for id: UUID) {
        let address = ViewerAddress.address(for: path, documents: documents.path)
        if desk.scratchpad?.tile.id == id { desk.scratchpad?.tile.address = address; return }
        for i in desk.spaces.indices where desk.spaces[i].root?.tiles.contains(where: { $0.id == id }) == true {
            desk.spaces[i].root = desk.spaces[i].root?.replacing(id) {
                var updated = $0
                updated.address = address
                return .leaf(updated)
            }
            return
        }
    }

    /// A file handed over by another app ("Open in OPad", a drop on the icon): copied into Shared under a free name,
    /// then shown in a Viewer (anything the Viewer can't show stays in Shared for Files).
    @discardableResult func importFile(_ url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        try? fm.createDirectory(at: sharedFolder, withIntermediateDirectories: true)
        let taken = Set((try? fm.contentsOfDirectory(atPath: sharedFolder.path)) ?? [])
        let name = FileNaming.unique(url.lastPathComponent, taken: taken)
        let target = sharedFolder.appendingPathComponent(name)
        do {
            try fm.copyItem(at: url, to: target)
        } catch {
            notice = "Couldn’t import “\(url.lastPathComponent)”"
            return nil
        }
        if ViewerMedia.of(name) != nil { openViewer(path: target.path) } else { notice = "Saved “\(name)” to Shared" }
        return target.path
    }
}

extension ShellScene {
    /// "Open in OPad" from the share sheet or the Files app while OPad is running.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        Self.importFiles(URLContexts.map(\.url).filter(\.isFileURL), into: window)
    }

    /// Files handed over at launch arrive once the desktop is up.
    static func importFiles(_ urls: [URL], into window: UIWindow?, attempt: Int = 0) {
        guard !urls.isEmpty else { return }
        guard let manager = (window as? ShellWindow)?.manager else {
            guard attempt < 40 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { importFiles(urls, into: window, attempt: attempt + 1) }
            return
        }
        for url in urls { manager.importFile(url) }
    }
}

/// Hype's deck keys, applied to the deck on screen.
extension WindowManager {
    func presentationKey(_ key: SlideDeck.Key) {
        guard var deck = presentation else { return }
        if deck.apply(key) { presentation = deck } else { presentation = nil }
    }
}
