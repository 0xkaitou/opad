import CoreGraphics
import Foundation

/// 2D cursor for the Emoji panel and the AppGrid (upstream `Emojis.qml` select/selectRow/selectPage).
struct GridNavigator: Equatable {
    var columns: Int
    var count: Int
    var selected = 0

    init(columns: Int, count: Int, selected: Int = 0) {
        self.columns = max(1, columns)
        self.count = max(0, count)
        self.selected = self.count == 0 ? 0 : min(max(0, selected), self.count - 1)
    }

    /// Left/Right: one cell, wrapping modulo the whole list.
    mutating func step(_ delta: Int) {
        guard count > 0 else { return }
        selected = ((selected + delta) % count + count) % count
    }

    /// Up/Down: one row (`columns` cells), clamped to the list ends.
    mutating func row(_ delta: Int) {
        guard count > 0 else { return }
        selected = min(max(0, selected + delta * columns), count - 1)
    }

    /// PageUp/PageDown: `visibleRows` rows, clamped.
    mutating func page(_ delta: Int, visibleRows: Int) {
        guard count > 0 else { return }
        selected = min(max(0, selected + delta * columns * max(1, visibleRows)), count - 1)
    }

    mutating func reset(count newCount: Int) {
        count = max(0, newCount)
        selected = 0
    }
}

/// Upstream `shell/plugins/emojis`: `emojis.json` rows `{e, k}` filtered by substring of the keyword text.
enum EmojiCatalog {
    struct Entry: Equatable, Decodable {
        let e: String
        let k: String
    }

    static let cardWidth: CGFloat = 400, cardHeight: CGFloat = 500
    static let padding: CGFloat = 18, header: CGFloat = 34, gap: CGFloat = 6
    static let cell: CGFloat = 44, glyphSize: CGFloat = 24
    static let limit = 1000

    static func parse(_ data: Data) -> [Entry] {
        ((try? JSONDecoder().decode([Entry].self, from: data)) ?? []).filter { !$0.e.isEmpty }
    }

    static func filter(_ emojis: [Entry], query: String, limit: Int = limit) -> [Entry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard limit > 0 else { return [] }
        var out: [Entry] = []
        for item in emojis where needle.isEmpty || item.k.lowercased().contains(needle) {
            out.append(item)
            if out.count >= limit { break }
        }
        return out
    }

    /// Card clamps to the screen minus `gaps_out` on each side.
    static func size(in screen: CGSize) -> CGSize {
        CGSize(width: min(cardWidth, screen.width - ShellGeometry.outerGap * 2),
               height: min(cardHeight, screen.height - ShellGeometry.outerGap * 2))
    }

    static func columns(cardWidth: CGFloat) -> Int {
        max(1, Int(((cardWidth - padding * 2) / cell).rounded(.down)))
    }
}

/// Upstream `image-picker/ImagePickerModel.js`: one carousel for themes and wallpapers.
struct ImagePickerModel: Equatable {
    struct Item: Equatable, Identifiable {
        var id: String
        var label: String
        var imagePath: String?
    }

    enum Source: String, Equatable { case themes, backgrounds }

    static let expanded = CGSize(width: 768, height: 475)
    static let slice = CGSize(width: 108, height: 432)
    static let sliceSpacing: CGFloat = -30
    static let skew: CGFloat = 28
    static let dimAlpha = 0.42
    static let selectedStroke: CGFloat = 3, slicedStroke: CGFloat = 1
    static let labelSize: CGFloat = 24

    let source: Source
    private(set) var items: [Item]
    private(set) var filter = ""
    private(set) var selectedID: String?

    /// Opens pre-selected on `currentID` (the active theme or wallpaper), else the first item.
    init(source: Source, items: [Item], currentID: String?) {
        self.source = source
        self.items = items
        self.selectedID = items.contains { $0.id == currentID } ? currentID : items.first?.id
    }

    func matches(_ item: Item) -> Bool {
        let needle = filter.lowercased()
        return needle.isEmpty || item.label.lowercased().contains(needle) || item.id.lowercased().contains(needle)
    }

    var visible: [Item] { items.filter(matches) }
    var position: Int { visible.firstIndex { $0.id == selectedID } ?? 0 }
    var selected: Item? { visible.indices.contains(position) ? visible[position] : nil }

    /// Arrows/Tab: modulo wrap through the filtered list.
    mutating func move(_ delta: Int) {
        let list = visible
        guard !list.isEmpty else { return }
        selectedID = list[((position + delta) % list.count + list.count) % list.count].id
    }

    mutating func select(_ id: String) { if visible.contains(where: { $0.id == id }) { selectedID = id } }

    /// Typing filters; selection stays if it still matches, otherwise the first match.
    mutating func setFilter(_ text: String) {
        filter = text
        let list = visible
        if !list.contains(where: { $0.id == selectedID }) { selectedID = list.first?.id }
    }

    /// Esc: clear the filter first; false when there is nothing to clear (the picker then closes).
    mutating func clearFilter() -> Bool {
        guard !filter.isEmpty else { return false }
        setFilter("")
        return true
    }

    /// Cards rendered around the selection: (item, relative index), bounded by `radius` each side.
    func window(radius: Int) -> [(item: Item, relative: Int)] {
        let list = visible
        let pos = position
        guard !list.isEmpty else { return [] }
        return (max(0, pos - radius)..<min(list.count, pos + radius + 1)).map { (list[$0], $0 - pos) }
    }

    /// x of a card's leading edge inside a carousel `width` wide (selected card centred).
    static func cardX(relative: Int, carouselWidth: CGFloat) -> CGFloat {
        let step = slice.width + sliceSpacing
        let previewX = (carouselWidth - expanded.width) / 2
        if relative == 0 { return previewX }
        if relative < 0 { return previewX + CGFloat(relative) * step }
        return previewX + expanded.width + sliceSpacing + CGFloat(relative - 1) * step
    }
}

/// Upstream `omarchy-menu-keybindings`: a flat list of column-padded "CHORD → Action" rows.
enum KeybindingMenuRows {
    /// R24c n-N9: the list keeps the height it opened with (every row, capped at 70% of the screen), so filtering never
    /// shrinks the centred card and the search field never moves (it jumped from y186 to y593 while typing).
    static let rowHeight: CGFloat = 50
    static func listHeight(allRows: Int, available: CGFloat) -> CGFloat {
        min(CGFloat(max(allRows, 1)) * rowHeight, available * 0.7)
    }

    struct Row: Equatable, Identifiable {
        let id: String
        let chord: String
        let title: String
        let action: String
        let text: String
    }

    static let cardWidth: CGFloat = 800

    static let modifierGlyphs: Set<String> = ["⌘", "⌥", "⌃", "⇧", "⎈", "⌃⌥"]

    /// "⌥ ⇧ /" → "⌥+⇧+/". Per " / " alternative, only the leading run of modifier glyphs is joined with "+" ("⌘ C / ⌘ V" →
    /// "⌘+C / ⌘+V"). Prose ("tap ‹ on the bar") is left alone and a literal "+" key is never turned into "+++".
    static func chord(from shortcut: String) -> String {
        shortcut.components(separatedBy: " / ").map(segment).joined(separator: " / ")
    }

    private static func segment(_ text: String) -> String {
        let tokens = text.split(separator: " ").map(String.init)
        var mods: [String] = []
        var index = 0
        while index < tokens.count {
            if modifierGlyphs.contains(tokens[index]) { mods.append(tokens[index]) }
            else if tokens[index] == "+", !mods.isEmpty, index + 1 < tokens.count { /* written separator */ }
            else { break }
            index += 1
        }
        guard !mods.isEmpty else { return text }
        var rest = Array(tokens[index...])
        if rest == ["+"] { rest = ["Plus"] }
        return (mods + (rest.isEmpty ? [] : [rest.joined(separator: " ")])).joined(separator: "+")
    }

    static func rows(from entries: [KeybindingEntry]) -> [Row] {
        // A command with no chord (tile-private) is still listed, so it can be found and run from here.
        let usable = entries.filter { !$0.shortcut.isEmpty || $0.action == "tile-private" }
        let chords = usable.map { chord(from: $0.shortcut) }
        let width = chords.map(\.count).max() ?? 0
        return zip(usable, chords).map { entry, chord in
            let pad = String(repeating: " ", count: max(0, width - chord.count))
            return Row(id: entry.id, chord: chord, title: entry.title, action: entry.action,
                       text: chord + pad + " → " + entry.title)
        }
    }

    static func filter(_ rows: [Row], query: String) -> [Row] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return rows }
        return rows.filter { $0.text.lowercased().contains(needle) }
    }
}
