import Foundation
import CoreGraphics

/// Pure geometry and layout policy for Compact iPhone Mode (universal iOS).
enum CompactLayout {
    static let compactWidthThreshold: CGFloat = 600
    static let outerGap: CGFloat = 4
    static let innerGap: CGFloat = 4
    static let quickKeysHeight: CGFloat = 40

    enum Mode: String, Codable, Equatable {
        case monocle
        case splitVertical
    }

    struct Placement: Equatable {
        let tile: Tile
        let frame: CGRect
        let visible: Bool
    }

    static func isCompact(width: CGFloat, horizontalSizeClassCompact: Bool) -> Bool {
        horizontalSizeClassCompact || (width > 0 && width < compactWidthThreshold)
    }

    /// Computes tile area size on compact displays, accounting for top safe inset
    /// (Dynamic Island / notch), Waybar (28pt), optional quick-key strip, and bottom safe inset.
    static func areaSize(
        for screen: CGSize,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        quickKeys: Bool,
        fullscreen: Bool
    ) -> CGSize {
        guard screen.width > 0, screen.height > 0 else { return .zero }
        if fullscreen {
            return screen
        }
        let topChrome = safeTop + ShellGeometry.waybarHeight + outerGap
        let bottomChrome = safeBottom + (quickKeys ? quickKeysHeight + outerGap : outerGap)
        return CGSize(
            width: max(0, screen.width - 2 * outerGap),
            height: max(0, screen.height - topChrome - bottomChrome)
        )
    }

    /// Computes monocle-first (or optional 2-tile vertical split) tile placements
    /// without destroying off-screen tiles' live SSH/Web sessions.
    static func placements(
        tiles: [Tile],
        focus: UUID?,
        in bounds: CGRect,
        mode: Mode,
        gap: CGFloat = innerGap
    ) -> [Placement] {
        guard !tiles.isEmpty else { return [] }
        let focusedIndex = tiles.firstIndex { $0.id == focus } ?? 0

        if mode == .splitVertical && tiles.count >= 2 && bounds.height >= 220 {
            let companionIndex = (focusedIndex + 1) % tiles.count
            let (topRect, bottomRect) = Node.parts(bounds, .rows, 0.5, gap)
            return tiles.enumerated().map { idx, tile in
                if idx == focusedIndex {
                    return Placement(tile: tile, frame: topRect, visible: true)
                }
                if idx == companionIndex {
                    return Placement(tile: tile, frame: bottomRect, visible: true)
                }
                return Placement(tile: tile, frame: bounds, visible: false)
            }
        }

        return tiles.enumerated().map { idx, tile in
            Placement(tile: tile, frame: bounds, visible: idx == focusedIndex)
        }
    }

    /// Workspaces shown in the compact iPhone Waybar: workspaces 1...5 plus the active
    /// workspace if the user jumped to 6...9, keeping the bar crisp on narrow screens.
    static func visibleWorkspaces(active: Int, occupied: Set<Int>, total: Int = 9) -> [Int] {
        let baseCount = min(5, total)
        var spaces = Array(0..<baseCount)
        if active >= baseCount, active < total {
            spaces.append(active)
        } else {
            for extra in baseCount..<total where occupied.contains(extra) && spaces.count < 6 {
                spaces.append(extra)
            }
        }
        return spaces
    }

    /// Tile counter label for compact Waybar center (e.g. "2/3"), nil when <= 1 tile.
    static func tileCounter(tiles: [Tile], focus: UUID?) -> String? {
        guard tiles.count > 1 else { return nil }
        let idx = (tiles.firstIndex { $0.id == focus } ?? 0) + 1
        return "\(idx)/\(tiles.count)"
    }
}
