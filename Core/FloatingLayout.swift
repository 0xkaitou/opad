import CoreGraphics
import Foundation

/// How a workspace arranges its windows. Mirrors Omarchy 4.6's per-workspace layout modes
/// (`omarchy-hyprland-workspace-layout-toggle`: dwindle, floating, scrolling). "tiling" is Omarchy's "dwindle".
enum WorkspaceLayoutMode: String, Codable, CaseIterable, Equatable {
    case tiling, floating, scrolling

    /// SUPER+L cycles forward (tiling -> floating -> scrolling); SUPER+ALT+L cycles back.
    func next(backwards: Bool = false) -> WorkspaceLayoutMode {
        let all = Self.allCases
        let i = all.firstIndex(of: self) ?? 0
        return all[(i + (backwards ? all.count - 1 : 1)) % all.count]
    }

    static func parse(_ value: String?) -> WorkspaceLayoutMode {
        switch value?.lowercased() {
        case "floating": return .floating
        case "scrolling": return .scrolling
        default: return .tiling
        }
    }
}

/// Pure floating-window geometry, a port of Omarchy 4.6 `default/hypr/workspace-modes.lua`.
/// No UIKit/SwiftUI: every number is in the caller's area coordinates (origin top-left), so a Kotlin
/// port (see docs/SHARED-WM-CONTRACT.md) must produce identical frames for identical inputs.
enum FloatingLayout {
    /// Every floating window carries a titlebar of this height (Omarchy `TITLEBAR_HEIGHT`).
    static let titlebarHeight: CGFloat = 30
    /// Each newly opened window steps this far down and right of the last (`CASCADE_STEP`).
    static let cascadeStep: CGFloat = 36
    /// The cascade wraps after this many windows (`CASCADE_SLOTS`).
    static let cascadeSlots = 4
    /// A window floated in place is drawn in by this much on every side (`IN_PLACE_INSET`).
    static let inPlaceInset: CGFloat = 10
    /// A window covering more than this share of the area in both directions is re-centred instead (`LONE_SHARE`).
    static let loneShare: CGFloat = 0.8
    /// Default open size: min(1100, 0.64 w) by min(760, 0.68 h) (`OPEN_WIDTH`, `OPEN_HEIGHT`).
    static let openWidthCap: CGFloat = 1100, openHeightCap: CGFloat = 760
    static let openWidthShare: CGFloat = 0.64, openHeightShare: CGFloat = 0.68
    /// Smallest a window may be resized to (matches the tiling minimum).
    static let minSize = CGSize(width: 160, height: 100)
    /// Keyboard resize steps from Omarchy: plain, with Alt (little), with Ctrl (a lot).
    static let resizeStep: CGFloat = 100, resizeStepFine: CGFloat = 25, resizeStepCoarse: CGFloat = 300

    /// Size a freshly opened (or re-centred) window gets in `area`.
    static func openSize(in area: CGRect) -> CGSize {
        CGSize(width: min(openWidthCap, (area.width * openWidthShare).rounded(.down)),
               height: min(openHeightCap, (area.height * openHeightShare).rounded(.down)))
    }

    /// Centred frame stepped by `cascadeIndex` (wrapped to `cascadeSlots`) down and to the right.
    static func openFrame(in area: CGRect, cascadeIndex: Int) -> CGRect {
        let size = openSize(in: area)
        let step = CGFloat(((cascadeIndex % cascadeSlots) + cascadeSlots) % cascadeSlots) * cascadeStep
        let frame = CGRect(x: area.midX - size.width / 2 + step, y: area.midY - size.height / 2 + step,
                           width: size.width, height: size.height)
        return clamped(frame, in: area)
    }

    /// R24e t-P1-1: cascade steps tried in order: the four primary slots and on down the diagonal first, then up it.
    /// Stepping up put each new window's body over the titlebar of the window below it.
    static let cascadeOffsets: [Int] = Array(0...(cascadeSlots * 3)) + Array((-cascadeSlots * 3)...(-1)).reversed()

    /// The first cascade step from `base` whose titlebar no other window covers (`covers(other, candidate)`). When every
    /// step is taken, the one covering the fewest titlebars; never just slot 0 on top of another window.
    static func freeSlot(for base: CGRect, avoiding others: [CGRect], in area: CGRect,
                         covers: (CGRect, CGRect) -> Bool) -> CGRect {
        var best: (frame: CGRect, hits: Int)?
        var tried: [CGRect] = []
        // The diagonal first; a window the clamp pins in place (tall or wide) then tries every row and column of the area,
        // rows below and columns right of `base` first.
        var candidates = cascadeOffsets.map { k in
            clamped(base.offsetBy(dx: CGFloat(k) * cascadeStep, dy: CGFloat(k) * cascadeStep), in: area)
        }
        let rows = max(0, Int(((area.height - base.height) / cascadeStep).rounded(.down))) + 1
        let columns = max(0, Int(((area.width - base.width) / cascadeStep).rounded(.down))) + 1
        for row in downRightFirst(count: rows, from: base.minY, origin: area.minY) {
            for column in downRightFirst(count: columns, from: base.minX, origin: area.minX) {
                candidates.append(clamped(CGRect(x: area.minX + CGFloat(column) * cascadeStep, y: area.minY + CGFloat(row) * cascadeStep,
                                                 width: base.width, height: base.height), in: area))
            }
        }
        var bestScore: (stacks: Int, hits: Int, hidden: CGFloat)?
        for candidate in candidates {
            if tried.contains(candidate) { continue }
            tried.append(candidate)
            let hits = others.filter { covers($0, candidate) }.count
            if hits == 0 { return candidate }
            // R24e t-P1-1: on a crowded area every slot hides some bar. Never squarely on another window while any other
            // spot exists; then the fewest bars, then the least bar area hidden, so part of each one stays reachable.
            let stacks = others.contains { abs($0.minX - candidate.minX) < 1 && abs($0.minY - candidate.minY) < 1 } ? 1 : 0
            let hidden = others.reduce(CGFloat(0)) { $0 + hiddenBar(of: $1, by: candidate) }
            let better: Bool
            if let b = bestScore {
                better = stacks != b.stacks ? stacks < b.stacks : hits != b.hits ? hits < b.hits : hidden < b.hidden - 0.5
            } else { better = true }
            if better { best = (candidate, hits); bestScore = (stacks, hits, hidden) }
        }
        return best?.frame ?? clamped(base, in: area)
    }

    /// Area of `other`'s titlebar (the bar above its frame) that `window`, bar and body, would cover.
    static func hiddenBar(of other: CGRect, by window: CGRect) -> CGFloat {
        let bar = CGRect(x: other.minX, y: other.minY - titlebarHeight, width: other.width, height: titlebarHeight)
        let whole = CGRect(x: window.minX, y: window.minY - titlebarHeight, width: window.width, height: window.height + titlebarHeight)
        let hit = bar.intersection(whole)
        return hit.isNull ? 0 : hit.width * hit.height
    }

    /// Grid steps 0...count: those at or past `start` ascending, then the ones before it nearest first.
    static func downRightFirst(count: Int, from start: CGFloat, origin: CGFloat) -> [Int] {
        let first = min(count, max(0, Int(((start - origin) / cascadeStep).rounded(.up))))
        return Array(first...count) + Array(0..<first).reversed()
    }

    /// Frame for a window floated out of tiling: it keeps its tiled `spot` drawn in by the inset (and lowered for the
    /// titlebar); one that fills the area, or is not wholly in view, takes the centred open frame instead.
    static func floatedFrame(from spot: CGRect, in area: CGRect, cascadeIndex: Int) -> CGRect {
        let inView = area.contains(spot)
        let fills = spot.width > area.width * loneShare && spot.height > area.height * loneShare
        if inView && !fills {
            return clamped(CGRect(x: spot.minX + inPlaceInset, y: spot.minY + inPlaceInset + titlebarHeight,
                                  width: spot.width - inPlaceInset * 2,
                                  height: spot.height - inPlaceInset * 2 - titlebarHeight), in: area)
        }
        return openFrame(in: area, cascadeIndex: cascadeIndex)
    }

    /// Keeps the frame inside `area` and at least `minSize`; the titlebar (top 30pt) always stays reachable.
    static func clamped(_ frame: CGRect, in area: CGRect) -> CGRect {
        var f = frame
        f.size.width = min(max(f.width, minSize.width), max(minSize.width, area.width))
        f.size.height = min(max(f.height, minSize.height), max(minSize.height, area.height))
        f.origin.x = min(max(f.minX, area.minX), area.maxX - f.width)
        f.origin.y = min(max(f.minY, area.minY + titlebarHeight), max(area.minY + titlebarHeight, area.maxY - f.height))
        return f
    }

    /// Drag-move by `delta` (titlebar drag, or SUPER + drag).
    static func moved(_ frame: CGRect, by delta: CGSize, in area: CGRect) -> CGRect {
        clamped(frame.offsetBy(dx: delta.width, dy: delta.height), in: area)
    }

    enum Edge: Equatable { case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight }

    /// Drag-resize from `edge` by `delta`, honouring `minSize` by pinning the opposite edge.
    static func resized(_ frame: CGRect, edge: Edge, by delta: CGSize, in area: CGRect) -> CGRect {
        var minX = frame.minX, maxX = frame.maxX, minY = frame.minY, maxY = frame.maxY
        switch edge {
        case .left, .topLeft, .bottomLeft: minX = min(minX + delta.width, maxX - minSize.width)
        case .right, .topRight, .bottomRight: maxX = max(maxX + delta.width, minX + minSize.width)
        default: break
        }
        switch edge {
        case .top, .topLeft, .topRight: minY = min(minY + delta.height, maxY - minSize.height)
        case .bottom, .bottomLeft, .bottomRight: maxY = max(maxY + delta.height, minY + minSize.height)
        default: break
        }
        return clamped(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY), in: area)
    }

    /// Keyboard resize (SUPER + resize keys): grows/shrinks the right/bottom edges by `dx`, `dy`.
    static func resizedByKeys(_ frame: CGRect, dx: CGFloat, dy: CGFloat, in area: CGRect) -> CGRect {
        resized(frame, edge: .bottomRight, by: CGSize(width: dx, height: dy), in: area)
    }

    /// Mapped frame -> tile order: front-most last. `order` is back-to-front; `raise` moves one id to the front.
    static func raised(_ id: UUID, in order: [UUID]) -> [UUID] { order.filter { $0 != id } + [id] }

    /// Alt+Tab style cycle: the next window id after `current` in `order` (wraps), nil when fewer than two.
    static func cycled(from current: UUID?, in order: [UUID], backwards: Bool = false) -> UUID? {
        guard order.count > 1 else { return order.first }
        let i = current.flatMap { order.firstIndex(of: $0) } ?? 0
        return order[(i + (backwards ? order.count - 1 : 1)) % order.count]
    }

    /// Maximized window: fills `area` with its titlebar sitting on the area's top edge (titlebar double-click).
    static func maximized(in area: CGRect) -> CGRect {
        clamped(CGRect(x: area.minX, y: area.minY + titlebarHeight, width: area.width, height: area.height - titlebarHeight), in: area)
    }

    /// Rect of the titlebar for a window frame.
    static func titlebar(of frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY - titlebarHeight, width: frame.width, height: titlebarHeight)
    }
}
