import CoreGraphics
import Foundation

/// Hyprland muscle memory: hold the window-manager modifier and drag anywhere on a floating window to move it;
/// add Shift (or use a secondary-button drag) to resize from the nearest corner. No titlebar or grip needed.
enum WindowDragAction: Equatable {
    case move
    case resize(FloatingLayout.Edge)
}

enum WindowPointerDrag {
    /// `nil` when the modifier is not held, so ordinary drags and taps pass through to the window content.
    static func action(modifier: Bool, shift: Bool, secondaryButton: Bool, start: CGPoint, in frame: CGRect) -> WindowDragAction? {
        guard modifier else { return nil }
        return (shift || secondaryButton) ? .resize(nearestCorner(of: start, in: frame)) : .move
    }

    /// The corner of the quadrant containing `point` (centre ties go to the bottom-right, the stock grip).
    static func nearestCorner(of point: CGPoint, in frame: CGRect) -> FloatingLayout.Edge {
        let left = point.x < frame.midX, top = point.y < frame.midY
        switch (left, top) {
        case (true, true): return .topLeft
        case (false, true): return .topRight
        case (true, false): return .bottomLeft
        case (false, false): return .bottomRight
        }
    }

    /// Top-most window whose frame (titlebar included) contains `point`. `windows` is back to front.
    static func hit(_ point: CGPoint, windows: [(id: UUID, frame: CGRect)]) -> UUID? {
        windows.last { $0.frame.union(FloatingLayout.titlebar(of: $0.frame)).contains(point) }?.id
    }

    static func frame(_ action: WindowDragAction, from start: CGRect, translation: CGSize, in area: CGRect) -> CGRect {
        switch action {
        case .move: return FloatingLayout.moved(start, by: translation, in: area)
        case let .resize(edge): return FloatingLayout.resized(start, edge: edge, by: translation, in: area)
        }
    }
}
