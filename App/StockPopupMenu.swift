import SwiftUI
import UIKit

/// One row of a stock popup menu. A row with `submenu` opens it beside the menu instead of running `action`.
struct StockMenuRow: Identifiable {
    let id: String
    var title: String
    var checked = false
    var destructive = false
    var submenu: [StockMenuRow]? = nil
    var action: () -> Void = {}

    init(_ title: String, id: String? = nil, checked: Bool = false, destructive: Bool = false, submenu: [StockMenuRow]? = nil, action: @escaping () -> Void = {}) {
        self.id = id ?? title
        self.title = title
        self.checked = checked
        self.destructive = destructive
        self.submenu = submenu
        self.action = action
    }
}

/// Omarchy 4.6 stock popup menu (`shell/Ui/PopupMenuRow.qml`, dock `DockWindow.qml` menu): theme `bg` fill, 1 px accent
/// border, 4 pt padding, 0 px corners, min width 140, sharp 28 pt rows, monospace `fg` label 10 pt from the left,
/// `fg @ 0.08` hover/highlight fill, accent ✓ for checked rows and › for submenus (which open to the side).
struct StockPopupMenu: View {
    let theme: Theme
    let rows: [StockMenuRow]
    let dismiss: () -> Void
    /// The space the menu may use, in its own coordinates (origin = the card's top-left). A submenu flips to the left or
    /// slides up to stay inside it. Nil: no limit (opens to the right, level with its row).
    var room: CGRect? = nil
    /// Optional keyboard-selected row index (highlighted in accent tint, used by keyboard-opened menus).
    var selectedIndex: Int? = nil
    @State private var hovered: String?
    @State private var open: String?
    @State private var cardSize: CGSize = .zero
    @State private var subSize: CGSize = .zero

    static let rowHeight: CGFloat = 28, padding: CGFloat = 4, minWidth: CGFloat = 140, labelInset: CGFloat = 10
    static let hoverAlpha = 0.08

    /// R22b d-N3 / A7-B4: the submenu is an overlay, so opening it never changes the menu's measured size and the parent
    /// card stays exactly where it was. (It used to be laid out beside the card; the host re-centred the wider pair on its
    /// anchor, the card jumped under the finger, and a double-tap on Visibility landed on "Always hidden".)
    var body: some View {
        card(rows, highlight: open)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { cardSize = $0 }
            .overlay(alignment: .topLeading) {
                if let open, let index = rows.firstIndex(where: { $0.id == open }), let sub = rows[index].submenu {
                    let at = Self.submenuOrigin(card: cardSize, submenu: subSize, row: index, room: room)
                    StockPopupMenu(theme: theme, rows: sub, dismiss: dismiss,
                                   room: room.map { $0.offsetBy(dx: -at.x, dy: -at.y) })
                        .onGeometryChange(for: CGSize.self, of: { $0.size }) { subSize = $0 }
                        .offset(x: at.x, y: at.y)
                        .opacity(subSize == .zero ? 0 : 1)
                        .transition(.opacity)
                }
            }
            .fixedSize()
    }

    /// Where a submenu's top-left goes, relative to the card: to the right of the card level with its row, flipped to the
    /// left when the right side has no room, and slid up (never above `room`) when it would run off the bottom.
    static func submenuOrigin(card: CGSize, submenu: CGSize, row: Int, room: CGRect?) -> CGPoint {
        var x = card.width, y = CGFloat(row) * rowHeight
        guard let room else { return CGPoint(x: x, y: y) }
        if x + submenu.width > room.maxX, -submenu.width >= room.minX { x = -submenu.width }
        if y + submenu.height > room.maxY { y = max(room.minY, room.maxY - submenu.height) }
        return CGPoint(x: x, y: y)
    }

    private func card(_ list: [StockMenuRow], highlight: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, row in
                let isSelected = selectedIndex == index
                let isHighlighted = hovered == row.id || highlight == row.id
                HStack(spacing: 12) {
                    Text(row.title).lineLimit(1).foregroundStyle(Color(row.destructive ? theme.err : theme.fg))
                    Spacer(minLength: 0)
                    if row.checked { Text("✓").foregroundStyle(Color(theme.accent)) }
                    else if row.submenu != nil { Text("›").foregroundStyle(Color(theme.fg)) }
                }
                .padding(.horizontal, Self.labelInset)
                .frame(minWidth: Self.minWidth, maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
                .background(isSelected ? Color(theme.accent).opacity(0.22) : (isHighlighted ? Color(theme.fg).opacity(Self.hoverAlpha) : .clear))
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { hovered = row.id; if row.submenu != nil { open = row.id } }
                    else if hovered == row.id { hovered = nil }
                }
                .onTapGesture { select(row) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.title)
                .accessibilityAddTraits(.isButton)
                .accessibilityAddTraits(row.checked ? .isSelected : [])
            }
        }
        .font(StockAppearance.font(size: 12))
        .padding(Self.padding)
        .background(Color(theme.bg))
        .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1) }
    }

    private func select(_ row: StockMenuRow) {
        if row.submenu != nil {
            withAnimation(StockMotion.fadeIn) { open = open == row.id ? nil : row.id }
            return
        }
        dismiss()
        row.action()
    }
}

/// Full-stage layer that shows a `StockPopupMenu` at `anchor` (the host's coordinates, like `stage`), kept inside `stage`,
/// and closes on any tap outside it. The host owns the presentation state and wraps changes in `StockMotion.fadeLayersIn/Out`.
struct StockPopupLayer: View {
    let theme: Theme
    let anchor: CGPoint
    let stage: CGRect
    let rows: [StockMenuRow]
    let dismiss: () -> Void
    /// Optional placement from the measured menu size (e.g. centred above a dock icon); default puts the top-left at `anchor`.
    var place: ((CGSize) -> CGPoint)? = nil
    /// Where submenus may open, in the host's coordinates (default `stage`); the dock keeps them off its own icons.
    var submenuRoom: CGRect? = nil
    /// Optional keyboard-selected row index.
    var selectedIndex: Int? = nil
    @State private var size: CGSize = .zero

    var body: some View {
        let origin = place?(size) ?? anchor
        let x = Self.clamp(origin.x, size.width, stage.minX, stage.maxX), y = Self.clamp(origin.y, size.height, stage.minY, stage.maxY)
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .onSecondaryClick { _ in dismiss() }
            // `size` is the parent card only (submenus are overlays), so opening one never moves the card.
            StockPopupMenu(theme: theme, rows: rows, dismiss: dismiss,
                           room: (submenuRoom ?? stage).offsetBy(dx: -x, dy: -y),
                           selectedIndex: selectedIndex)
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
                .offset(x: x - stage.minX, y: y - stage.minY)
                .opacity(size == .zero ? 0 : 1)
        }
        .frame(width: stage.width, height: stage.height, alignment: .topLeading)
        .position(x: stage.midX, y: stage.midY)
        .transition(.opacity)
    }

    static func clamp(_ origin: CGFloat, _ length: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        max(lower, min(origin, upper - length))
    }
}

/// Holds a weak UIView reference so SwiftUI gestures (e.g. touch long-press) and tile overlays can convert points
/// to/from window coordinates without adding a GeometryReader per row.
@MainActor final class SecondaryClickViewBox {
    weak var view: UIView?

    var centerInWindow: CGPoint? {
        guard let view else { return nil }
        return view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    func localPoint(fromWindow point: CGPoint) -> CGPoint? {
        guard let view else { return nil }
        return view.convert(point, from: nil)
    }
}

/// Invisible non-interactive anchor placed in a tile's background so the tile can convert window-space click points
/// into its own local coordinate space (for `StockPopupLayer` anchoring inside scrollable subviews).
struct TileCoordinateProbe: UIViewRepresentable {
    let box: SecondaryClickViewBox

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        box.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { box.view = view }
}

/// Reports a pointer secondary click (location in the view's own coordinates, and optionally in window coordinates).
/// The overlay view only claims secondary-button pointer events, so taps, drags and hover still reach the content below.
struct SecondaryClickCatcher: UIViewRepresentable {
    let onSecondaryClick: (CGPoint) -> Void
    var onSecondaryClickInWindow: ((CGPoint) -> Void)? = nil
    var viewBox: SecondaryClickViewBox? = nil

    func makeUIView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.backgroundColor = .clear
        viewBox?.view = view
        let click = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        click.buttonMaskRequired = .secondary
        click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        view.addGestureRecognizer(click)
        return view
    }

    func updateUIView(_ view: CatcherView, context: Context) {
        viewBox?.view = view
        context.coordinator.handler = onSecondaryClick
        context.coordinator.windowHandler = onSecondaryClickInWindow
    }
    func makeCoordinator() -> Coordinator { Coordinator(onSecondaryClick, windowHandler: onSecondaryClickInWindow) }

    final class Coordinator: NSObject {
        var handler: (CGPoint) -> Void
        var windowHandler: ((CGPoint) -> Void)?
        init(_ handler: @escaping (CGPoint) -> Void, windowHandler: ((CGPoint) -> Void)? = nil) {
            self.handler = handler
            self.windowHandler = windowHandler
        }
        @objc func clicked(_ recognizer: UITapGestureRecognizer) {
            let local = recognizer.location(in: recognizer.view)
            handler(local)
            if let windowHandler {
                let inWindow = recognizer.view.map { $0.convert(local, to: nil) } ?? local
                windowHandler(inWindow)
            }
        }
    }

    final class CatcherView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let event, event.buttonMask.contains(.secondary), self.point(inside: point, with: event) else { return nil }
            return self
        }
    }
}

extension View {
    /// Pointer right-click handler for a stock popup menu; `point` is in this view's coordinates. Touch long press is added
    /// per call site so it can be ordered against that view's own tap and drag gestures.
    func onSecondaryClick(_ open: @escaping (CGPoint) -> Void) -> some View {
        overlay { SecondaryClickCatcher(onSecondaryClick: open) }
    }

    /// Pointer right-click handler reporting window-space coordinates (works cleanly inside ScrollViews and Miller columns).
    func onSecondaryClickInWindow(viewBox: SecondaryClickViewBox? = nil, _ open: @escaping (CGPoint) -> Void) -> some View {
        overlay { SecondaryClickCatcher(onSecondaryClick: { _ in }, onSecondaryClickInWindow: open, viewBox: viewBox) }
    }
}
