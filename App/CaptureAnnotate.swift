import UIKit
import PencilKit

enum CaptureAnnotate {
    static let addressPrefix = "capture:"

    static func isCaptureTile(_ tile: Tile) -> Bool {
        tile.kind == .pencil && tile.address?.hasPrefix(addressPrefix) == true
    }

    static func underlayURL(for tile: Tile, in documents: URL) -> URL? {
        guard isCaptureTile(tile), let address = tile.address else { return nil }
        let name = String(address.dropFirst(addressPrefix.count))
        guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { return nil }
        return documents.appendingPathComponent(name)
    }

    static func loadUnderlay(for tile: Tile, in documents: URL) -> UIImage? {
        guard let url = underlayURL(for: tile, in: documents),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    static func saveUnderlay(_ image: UIImage, in documents: URL) throws -> String {
        guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        let name = "Capture-" + String(UUID().uuidString.prefix(8)) + ".underlay.png"
        try data.write(to: documents.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
        return addressPrefix + name
    }

    static func removeUnderlay(for tile: Tile, in documents: URL) {
        guard let url = underlayURL(for: tile, in: documents) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Returns true if a visible secure text field (e.g. SSH password entry) is active in the target region.
    @MainActor static func containsSecureField(in root: UIView, rect: CGRect? = nil) -> Bool {
        guard !root.isHidden, root.alpha > 0.01 else { return false }
        if let field = root as? UITextField, field.isSecureTextEntry, field.isFirstResponder || !(field.text ?? "").isEmpty {
            if let rect, let window = root.window {
                let frame = root.convert(root.bounds, to: window)
                if frame.intersects(rect) { return true }
            } else {
                return true
            }
        }
        for child in root.subviews {
            if containsSecureField(in: child, rect: rect) { return true }
        }
        return false
    }

    /// Captures a region of the shell window at device scale, clipped strictly to the layout area
    /// (excluding status bar and keyboard chrome).
    @MainActor static func captureRegion(in window: UIWindow, rect: CGRect) -> UIImage? {
        let clamped = rect.intersection(window.bounds).integral
        guard clamped.width >= 1, clamped.height >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, window.screen.scale)
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: clamped.size, format: format)
        return renderer.image { ctx in
            ctx.cgContext.translateBy(x: -clamped.minX, y: -clamped.minY)
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }

    /// Computes the aspect-fit rectangle for placing `imageSize` inside `bounds`.
    static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        let x = bounds.minX + (bounds.width - width) / 2
        let y = bounds.minY + (bounds.height - height) / 2
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Composites an optional immutable capture underlay underneath PencilKit strokes into one PNG-ready UIImage.
    static func composite(
        underlay: UIImage?,
        drawing: PKDrawing,
        canvasBounds: CGRect,
        paperColor: UIColor,
        scale: CGFloat = 2
    ) -> UIImage {
        let baseBounds: CGRect
        if underlay != nil {
            baseBounds = canvasBounds.isEmpty ? CGRect(x: 0, y: 0, width: 800, height: 600) : canvasBounds
        } else {
            let strokeBounds = drawing.bounds
            baseBounds = strokeBounds.isNull ? canvasBounds : strokeBounds.union(canvasBounds)
        }
        let safeBounds = (baseBounds.width > 0 && baseBounds.height > 0)
            ? baseBounds
            : CGRect(x: 0, y: 0, width: 640, height: 480)
        let maxSide = max(safeBounds.width, safeBounds.height)
        let effectiveScale = max(1, min(scale, 8192 / max(1, maxSide)))

        let format = UIGraphicsImageRendererFormat()
        format.scale = effectiveScale
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: safeBounds.size, format: format)
        return renderer.image { ctx in
            paperColor.setFill()
            ctx.fill(CGRect(origin: .zero, size: safeBounds.size))

            if let underlay {
                let target = aspectFitRect(
                    imageSize: underlay.size,
                    in: CGRect(origin: .zero, size: safeBounds.size)
                )
                underlay.draw(in: target)
            }

            let strokesImage = drawing.image(from: safeBounds, scale: effectiveScale)
            strokesImage.draw(in: CGRect(origin: .zero, size: safeBounds.size))
        }
    }
}
