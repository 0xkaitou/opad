import SwiftUI
import UIKit

@MainActor final class ClipboardHistoryStore: ObservableObject {
    static let shared = ClipboardHistoryStore()
    private static let vaultAccount = "clipboard/history"

    @Published private(set) var history = ClipboardHistory()
    private let defaults: UserDefaults
    private let useVault: Bool

    init(defaults: UserDefaults = .standard, useVault: Bool = true) {
        self.defaults = defaults
        self.useVault = useVault
        if useVault, defaults.bool(forKey: ClipboardHistory.persistPreferenceKey),
           let data = Vault.read(Self.vaultAccount) {
            history = ClipboardHistory.decode(data)
        }
    }

    var persistenceEnabled: Bool {
        defaults.bool(forKey: ClipboardHistory.persistPreferenceKey)
    }

    func setPersistence(_ enabled: Bool) {
        defaults.set(enabled, forKey: ClipboardHistory.persistPreferenceKey)
        guard useVault else { return }
        if enabled {
            persist()
        } else {
            try? Vault.save(Data(), Self.vaultAccount)
        }
    }

    @discardableResult
    func record(_ text: String, source: ClipboardSource) -> Bool {
        guard history.record(text, source: source) else { return false }
        if persistenceEnabled { persist() }
        return true
    }

    func remove(id: UUID) {
        history.remove(id: id)
        if persistenceEnabled { persist() }
    }

    func clear() {
        history.clear()
        if persistenceEnabled { persist() }
    }

    private func persist() {
        guard useVault, let data = try? history.encode() else { return }
        try? Vault.save(data, Self.vaultAccount)
    }
}

struct ClipboardModalView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var store: ClipboardHistoryStore
    @State private var query = ""
    @State private var selected = 0

    private var t: Theme { wm.theme }
    private var entries: [ClipboardEntry] { store.history.filtered(by: query) }
    private var totalRows: Int { entries.count + (store.history.items.isEmpty ? 0 : 1) }

    /// Upstream clipboard plugin: 875×600 centred split pane (history list left, full preview right) in menu chrome.
    static let cardWidth: CGFloat = 875, cardHeight: CGFloat = 600, padding: CGFloat = 18

    /// Tap-to-close area: everything under the bar (the bar stays live while the Clipboard is open).
    static func dismissRect(in size: CGSize, barHidden: Bool, position: BarPosition = .top) -> CGRect {
        BarPanelLayout.dismissRect(in: size, barVisible: !barHidden, position: position)
    }

    var body: some View {
        GeometryReader { geo in
            let width = min(Self.cardWidth, geo.size.width - ShellGeometry.outerGap * 2)
            let height = min(Self.cardHeight, geo.size.height - ShellGeometry.outerGap * 2)
            let backdrop = Self.dismissRect(in: geo.size, barHidden: wm.barHidden, position: wm.barPosition)
            ZStack {
                // The tint covers the whole screen, but the tap-to-close area stops under the bar, so a bar icon
                // switches straight to its panel in one tap (R22 C5, as R20 did for the bar panels).
                Color(t.bg).opacity(0.5).allowsHitTesting(false)
                Color.clear.contentShape(Rectangle()).onTapGesture { wm.dismiss() }.accessibilityHidden(true)
                    .frame(width: backdrop.width, height: backdrop.height)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: wm.barPosition == .bottom ? .top : .bottom)
                    .accessibilityIdentifier("clipboard-backdrop")
                HStack(spacing: 0) {
                    // Nothing to preview yet: the empty state spans the card instead of leaving its right 55% blank (R24 P2).
                    if store.history.items.isEmpty {
                        listColumn.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        listColumn.frame(width: (width - Self.padding * 2) * 0.45)
                        Rectangle().fill(Color(t.fg).opacity(0.2)).frame(width: 1)
                        previewPane.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(Self.padding)
                .frame(width: width, height: height)
                .pickerCard(t)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }

    private var previewPane: some View {
        ScrollView {
            if entries.indices.contains(selected) {
                Text(entries[selected].text)
                    .font(StockAppearance.font(size: 13, weight: .regular))
                    .foregroundStyle(Color(t.fg))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.leading, 12)
                    .accessibilityIdentifier("clipboard-preview")
            } else {
                Text(" ").frame(maxWidth: .infinity)
            }
        }
        .scrollClipDisabled(false)
        .clipped()
    }

    private var listColumn: some View {
        VStack(spacing: 0) {
            HStack {
                NerdIcon(BarGlyph.chevronRight, size: 15).foregroundStyle(Color(t.accent))
                // Same hardware-quiet search as AppGrid, Emojis and Themes: opened from a key chord, the field takes the
                // keys without raising the iOS keyboard; opened by touch, it waits for a tap (R22 C4).
                PickerSearchRow(theme: t, hardware: wm.hardwarePanel, prompt: "Search clipboard", text: $query, size: 15,
                                submit: { activate(copyOnly: false) })
                .hardwareKeyboardQuiet()
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
                .accessibilityIdentifier("clipboard-search-input")
                .onChange(of: query) { selected = 0 }
                Button("Esc") { wm.run("escape") }
                    .foregroundStyle(Color(t.fgMuted))
            }
            .padding(.horizontal, 12)
            .frame(height: 40)

            Rectangle().fill(Color(t.borderInactive)).frame(height: 1)

            if entries.isEmpty && store.history.items.isEmpty {
                VStack(spacing: 6) {
                    Text("Clipboard history is empty")
                    Text("Copy text anywhere in OPad and it lands here. \(wm.leader.glyph) ⇧ V opens this list.")
                        .font(StockAppearance.font(size: 11))
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(Color(t.fgMuted))
                .padding(.horizontal, 16)
                // Fill the list area so the search row stays pinned at the top of the card (R22 C4).
                .frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity)
            } else if entries.isEmpty {
                Text("No matching clipboard items")
                    .foregroundStyle(Color(t.fgMuted))
                    .frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                let isSelected = index == selected
                                HStack(spacing: 8) {
                                    Button {
                                        selected = index
                                        activate(copyOnly: false)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Text(entry.preview)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                            Spacer(minLength: 8)
                                            Text(sourceLabel(entry.source))
                                                .font(StockAppearance.font(size: 11, weight: .regular))
                                                .foregroundStyle(Color(t.fgMuted))
                                        }
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    Button {
                                        store.remove(id: entry.id)
                                        clampSelection()
                                    } label: {
                                        Text("×")
                                            .foregroundStyle(Color(t.fgMuted))
                                            .frame(width: 24, height: 24)
                                    }
                                    .accessibilityLabel("Delete clipboard entry")
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Color(isSelected ? t.bg : t.surface))
                                .foregroundStyle(Color(isSelected ? t.accent : t.fg))
                                .overlay(alignment: .leading) {
                                    if isSelected { Rectangle().fill(Color(t.accent)).frame(width: 2) }
                                }
                                .id(entry.id.uuidString)
                            }
                            if !store.history.items.isEmpty {
                                let clearIndex = entries.count
                                let isSelected = selected == clearIndex
                                Button {
                                    store.clear()
                                    selected = 0
                                    wm.notifications.post(title: "Clipboard history cleared", kind: .info)
                                } label: {
                                    HStack {
                                        Text("Clear all")
                                        Spacer()
                                        Text("\(store.history.items.count) items")
                                            .font(StockAppearance.font(size: 11, weight: .regular))
                                            .foregroundStyle(Color(t.fgMuted))
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                                    .background(Color(isSelected ? t.bg : t.surface))
                                    .foregroundStyle(Color(isSelected ? t.err : t.fgMuted))
                                    .overlay(alignment: .leading) {
                                        if isSelected { Rectangle().fill(Color(t.accent)).frame(width: 2) }
                                    }
                                }
                                .id("clipboard-clear-all")
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .scrollClipDisabled(false)
                    .clipped()
                    .onChange(of: selected) {
                        if entries.indices.contains(selected) {
                            scroll.scrollTo(entries[selected].id.uuidString)
                        } else if selected == entries.count {
                            scroll.scrollTo("clipboard-clear-all")
                        }
                    }
                }
            }

            Rectangle().fill(Color(t.borderInactive)).frame(height: 1)
            HStack {
                Text("↵ paste  ⇧↵ copy  ⌫ delete")
                    .font(StockAppearance.font(size: 11, weight: .regular))
                    .foregroundStyle(Color(t.fgMuted))
                Spacer()
                Text("\(store.history.items.count)/\(ClipboardHistory.maxItems)")
                    .font(StockAppearance.font(size: 11, weight: .regular))
                    .foregroundStyle(Color(t.fgMuted))
            }
            .padding(.horizontal, 12)
            .frame(height: 24)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: wm.keyEvent?.0) {
            switch wm.keyEvent?.1 {
            case "modal-down":
                if totalRows > 0 { selected = min(totalRows - 1, selected + 1) }
            case "modal-up":
                selected = max(0, selected - 1)
            case "modal-return":
                activate(copyOnly: false)
            case "modal-shift-return":
                activate(copyOnly: true)
            case "modal-escape":
                if query.isEmpty { wm.dismiss() } else { query = "" }
            case "modal-delete":
                if query.isEmpty, entries.indices.contains(selected) {
                    store.remove(id: entries[selected].id)
                    clampSelection()
                }
            default: break
            }
        }
        .accessibilityIdentifier("clipboard-history-modal")
    }

    private func clampSelection() {
        selected = max(0, min(max(0, totalRows - 1), selected))
    }

    private func sourceLabel(_ source: ClipboardSource) -> String {
        switch source {
        case .osc52: return "OSC 52"
        case .localCopy: return "copy"
        case .pasteboardRead: return "paste"
        }
    }

    private func activate(copyOnly: Bool) {
        if selected == entries.count && !store.history.items.isEmpty {
            store.clear()
            selected = 0
            wm.notifications.post(title: "Clipboard history cleared", kind: .info)
            return
        }
        guard entries.indices.contains(selected) else { return }
        let entry = entries[selected]
        AppPasteboard.board.string = entry.text
        wm.dismiss()
        if copyOnly {
            wm.notifications.post(title: "Copied to clipboard", kind: .confirmation)
        } else {
            wm.pasteTextIntoFocusedTile(entry.text)
        }
    }
}
