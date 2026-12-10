import CoreGraphics

/// Batch B c P1: ⌥⇧C hides an overlay (toast stack, capture card, OSD) only when it sits over the shot, so toasts
/// elsewhere never blink off. An overlay whose frame is not known yet counts as over it.
enum CaptureOverlayCheck {
    static func hides(overlays: [CGRect], target: CGRect) -> Bool {
        overlays.contains(where: { covers($0, target) })
    }

    /// Batch B r2 P1: which of the shown overlays to hide, each on its own. One shared flag blinked toasts that were
    /// nowhere near the shot whenever the card over it was hidden.
    static func hidden<Kind: Hashable>(shown: [Kind: CGRect], target: CGRect) -> Set<Kind> {
        Set(shown.filter { covers($0.value, target) }.keys)
    }

    private static func covers(_ frame: CGRect, _ target: CGRect) -> Bool {
        // A shown overlay not measured yet (no frame, or an empty one) counts as over the shot.
        frame.isInfinite || frame.isNull || frame.isEmpty || frame.intersects(target)
    }
}
