import CoreGraphics

/// Pixel size a terminal's Metal drawable must have so view points map 1:1 to pixels at the window scale.
enum DrawableSize {
    static func pixels(bounds: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
    }
}
