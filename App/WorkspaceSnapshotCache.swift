import UIKit

/// Lightweight in-memory snapshot cache (max 9 workspaces, ~520×360 downscaled thumbnails)
/// powering the live-thumbnail mode of Waybar's Workspace Hover Preview.
/// Auto-evicts on memory warnings, invalidates when a workspace becomes empty, and safely
/// no-ops in headless/XCTest environments with no active window.
@MainActor final class WorkspaceSnapshotCache: ObservableObject {
    struct Entry {
        let image: UIImage
        let tileCount: Int
        let capturedAt: Date
    }

    static let maxEntries = 9
    static let maxPixelSize = CGSize(width: 520, height: 360)

    @Published private(set) var revision = 0
    private var entries: [Int: Entry] = [:]
    private var memoryWarningObserver: NSObjectProtocol?
    private var deferredCaptureTask: Task<Void, Never>?

    init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.clearAll()
            }
        }
    }

    deinit {
        deferredCaptureTask?.cancel()
        if let token = memoryWarningObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    var count: Int { entries.count }

    /// Returns the cached thumbnail only when the workspace's tile count still matches the snapshot.
    func snapshot(for workspace: Int, expectedTileCount: Int) -> UIImage? {
        guard expectedTileCount > 0, let entry = entries[workspace] else { return nil }
        guard entry.tileCount == expectedTileCount else { return nil }
        return entry.image
    }

    /// Stores a downscaled thumbnail for `workspace`, respecting the 9-entry cap.
    func store(image: UIImage, for workspace: Int, tileCount: Int) {
        guard (0..<Self.maxEntries).contains(workspace) else { return }
        guard tileCount > 0 else {
            invalidate(workspace: workspace)
            return
        }
        let downscaled = Self.downscale(image, maxSize: Self.maxPixelSize)
        entries[workspace] = Entry(image: downscaled, tileCount: tileCount, capturedAt: Date())
        if entries.count > Self.maxEntries {
            let sorted = entries.sorted { $0.value.capturedAt < $1.value.capturedAt }
            for (key, _) in sorted.prefix(entries.count - Self.maxEntries) {
                entries.removeValue(forKey: key)
            }
        }
        revision += 1
    }

    /// Captures the active workspace stage from `window` into a lightweight ~520×360 thumbnail.
    /// Safely no-ops if headless/XCTest (`window == nil`), empty, or zero-sized.
    func capture(workspace: Int, tileCount: Int, from window: UIWindow?, cropTopInset: CGFloat = 0) {
        guard (0..<Self.maxEntries).contains(workspace) else { return }
        guard tileCount > 0 else {
            invalidate(workspace: workspace)
            return
        }
        guard let window, window.bounds.width > 10, window.bounds.height > 10,
              window.windowScene != nil else { return }

        let bounds = window.bounds
        let safeTop = min(max(0, cropTopInset), bounds.height * 0.25)
        let sourceSize = CGSize(width: bounds.width, height: max(1, bounds.height - safeTop))
        let targetSize = Self.fittedSize(for: sourceSize, maxSize: Self.maxPixelSize)
        let scaleX = targetSize.width / sourceSize.width
        let scaleY = targetSize.height / sourceSize.height

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { ctx in
            ctx.cgContext.scaleBy(x: scaleX, y: scaleY)
            ctx.cgContext.translateBy(x: 0, y: -safeTop)
            _ = window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        // Store the 1x downscaled opaque UIImage directly (~<=750 KB each, 9-entry cap, auto-evicted on memory warning).
        // Avoids synchronous MainActor JPEG encode + UIImage re-decode round-trip (25–80 ms hitch on workspace switch).
        entries[workspace] = Entry(image: rendered, tileCount: tileCount, capturedAt: Date())
        if entries.count > Self.maxEntries {
            let sorted = entries.sorted { $0.value.capturedAt < $1.value.capturedAt }
            for (key, _) in sorted.prefix(entries.count - Self.maxEntries) {
                entries.removeValue(forKey: key)
            }
        }
        revision += 1
    }

    /// Defers snapshot capture until after the 120 Hz workspace slide settles so switching workspaces
    /// never blocks `@MainActor` on the transition frame.
    func scheduleIdleCapture(
        workspace: Int,
        delayMilliseconds: Int = 450,
        captureBlock: @escaping @MainActor () -> (tileCount: Int, window: UIWindow?, cropTopInset: CGFloat)?
    ) {
        deferredCaptureTask?.cancel()
        guard (0..<Self.maxEntries).contains(workspace), NSClassFromString("XCTestCase") == nil else { return }
        deferredCaptureTask = Task { @MainActor [weak self] in
            if delayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            }
            guard !Task.isCancelled, let self else { return }
            guard let info = captureBlock() else { return }
            self.capture(
                workspace: workspace,
                tileCount: info.tileCount,
                from: info.window,
                cropTopInset: info.cropTopInset
            )
        }
    }

    func cancelDeferredCapture() {
        deferredCaptureTask?.cancel()
        deferredCaptureTask = nil
    }

    func invalidate(workspace: Int) {
        guard entries.removeValue(forKey: workspace) != nil else { return }
        revision += 1
    }

    func clearAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        revision += 1
    }

    static func fittedSize(for source: CGSize, maxSize: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return maxSize }
        let ratio = min(maxSize.width / source.width, maxSize.height / source.height, 1.0)
        return CGSize(
            width: max(1, (source.width * ratio).rounded()),
            height: max(1, (source.height * ratio).rounded())
        )
    }

    private static func downscale(_ image: UIImage, maxSize: CGSize) -> UIImage {
        let target = fittedSize(for: image.size, maxSize: maxSize)
        guard target.width < image.size.width || target.height < image.size.height else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
