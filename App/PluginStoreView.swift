import SwiftUI
import UIKit

/// PR-backed Plugin Store modal (`Omarchy Menu → Install → Plugin Store` and `Setup → Plugins → Browse Store`).
/// Sharp 0px Omarchy chrome matching `OmarchyMenuView` and `ClipboardModalView`.
struct PluginStoreView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var store: PluginStoreController

    @State private var category: PluginStoreCategory = .all
    @State private var query = ""
    @State private var urlInput = ""
    @State private var isInstallingURL = false
    @State private var urlFeedback: String?
    @State private var urlFeedbackIsError = false
    @State private var showURLRow = false

    private var t: Theme { wm.theme }

    static let cardWidth: CGFloat = 860
    static let cardHeight: CGFloat = 620
    static let padding: CGFloat = 18

    private var filtered: [PluginManifest] {
        store.filteredPlugins(category: category, query: query)
    }

    var body: some View {
        GeometryReader { geo in
            let width = min(Self.cardWidth, geo.size.width - ShellGeometry.outerGap * 2)
            let height = min(Self.cardHeight, geo.size.height - ShellGeometry.outerGap * 2)
            let backdrop = ClipboardModalView.dismissRect(in: geo.size, barHidden: wm.barHidden, position: wm.barPosition)
            ZStack {
                Color(t.bg).opacity(0.5).allowsHitTesting(false)
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { wm.dismiss() }
                    .accessibilityHidden(true)
                    .frame(width: backdrop.width, height: backdrop.height)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: wm.barPosition == .bottom ? .top : .bottom)
                    .accessibilityIdentifier("plugin-store-backdrop")

                VStack(alignment: .leading, spacing: 0) {
                    headerBar
                    Rectangle().fill(Color(t.fg).opacity(0.18)).frame(height: 1)
                    controlsBar
                    if showURLRow {
                        urlInstallRow
                        Rectangle().fill(Color(t.fg).opacity(0.14)).frame(height: 1)
                    }
                    if let feedback = urlFeedback ?? store.errorMessage ?? store.statusMessage {
                        statusBanner(feedback, isError: urlFeedbackIsError || store.errorMessage != nil)
                    }
                    if category == .builtIn {
                        builtInModulesList
                    } else {
                        pluginCatalogList
                    }
                    Rectangle().fill(Color(t.fg).opacity(0.18)).frame(height: 1)
                    footerBar
                }
                .frame(width: width, height: height, alignment: .topLeading)
                .pickerCard(t)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("plugin-store-modal")
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .onAppear {
            store.syncInstalled(from: wm.documents)
            store.statusMessage = nil
            store.errorMessage = nil
            Task { await store.refreshRemoteCatalog() }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            NerdIcon("󰏗", size: 16)
                .foregroundStyle(Color(t.accent))
            Text("Plugin Store")
                .font(StockAppearance.font(size: 14, weight: .bold))
                .foregroundStyle(Color(t.fg))
            Text(store.catalogSource == "live" ? "LIVE CATALOG" : "BUNDLED")
                .font(StockAppearance.font(size: 10, weight: .semibold))
                .foregroundStyle(Color(store.catalogSource == "live" ? t.ok : t.fgMuted))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay { Rectangle().strokeBorder(Color(store.catalogSource == "live" ? t.ok : t.borderInactive), lineWidth: 1) }
            Spacer()
            Button {
                showURLRow.toggle()
            } label: {
                HStack(spacing: 5) {
                    NerdIcon("󰌷", size: 12)
                    Text("Install from URL")
                        .font(StockAppearance.font(size: 11, weight: .semibold))
                }
                .foregroundStyle(Color(showURLRow ? t.bg : t.fg))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(showURLRow ? t.accent : t.surface))
                .overlay { Rectangle().strokeBorder(Color(showURLRow ? t.accent : t.borderInactive), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .accessibilityIdentifier("plugin-store-url-toggle")

            Button {
                Task { await store.refreshRemoteCatalog() }
            } label: {
                HStack(spacing: 4) {
                    NerdIcon("󰑐", size: 12)
                    Text(store.isRefreshing ? "Syncing..." : "Refresh")
                        .font(StockAppearance.font(size: 11, weight: .regular))
                }
                .foregroundStyle(Color(t.fgMuted))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .overlay { Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .disabled(store.isRefreshing)

            Button { wm.dismiss() } label: {
                Text("Esc")
                    .font(StockAppearance.font(size: 11, weight: .semibold))
                    .foregroundStyle(Color(t.fgMuted))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .overlay { Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .accessibilityIdentifier("plugin-store-close")
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 12)
    }

    private var controlsBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                ForEach(PluginStoreCategory.allCases) { tab in
                    let active = category == tab
                    Button {
                        category = tab
                    } label: {
                        Text(tab.title)
                            .font(StockAppearance.font(size: 12, weight: active ? .bold : .regular))
                            .foregroundStyle(Color(active ? t.accent : t.fgMuted))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(active ? t.surface : t.bg))
                            .overlay(alignment: .bottom) {
                                if active {
                                    Rectangle().fill(Color(t.accent)).frame(height: 2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .hoverEffectDisabled(true)
                    .accessibilityIdentifier("plugin-store-tab-\(tab.rawValue)")
                }
            }
            Spacer(minLength: 8)
            if category != .builtIn {
                HStack(spacing: 6) {
                    NerdIcon("󰍉", size: 13)
                        .foregroundStyle(Color(t.fgMuted))
                    TextField("Filter themes, widgets, web apps...", text: $query)
                        .font(StockAppearance.font(size: 12))
                        .foregroundStyle(Color(t.fg))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .accessibilityIdentifier("plugin-store-search")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Text("×")
                                .font(StockAppearance.font(size: 13, weight: .bold))
                                .foregroundStyle(Color(t.fgMuted))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .frame(width: 240)
                .background(Color(t.surface))
                .overlay { Rectangle().strokeBorder(Color(t.borderInactive), lineWidth: 1) }
            }
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 10)
    }

    private var urlInstallRow: some View {
        HStack(spacing: 8) {
            NerdIcon("󰌷", size: 13)
                .foregroundStyle(Color(t.accent))
            TextField("https://raw.githubusercontent.com/.../plugin.json", text: $urlInput)
                .font(StockAppearance.font(size: 12))
                .foregroundStyle(Color(t.fg))
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .accessibilityIdentifier("plugin-store-url-field")
            Button {
                installFromEnteredURL()
            } label: {
                Text(isInstallingURL ? "Validating..." : "Install URL")
                    .font(StockAppearance.font(size: 11, weight: .semibold))
                    .foregroundStyle(Color(t.bg))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(t.accent))
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .disabled(isInstallingURL || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("plugin-store-url-submit")
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 9)
        .background(Color(t.surface))
    }

    private func statusBanner(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            NerdIcon(isError ? "󰅚" : "󰄬", size: 13)
                .foregroundStyle(Color(isError ? t.err : t.ok))
            Text(text)
                .font(StockAppearance.font(size: 11, weight: .semibold))
                .foregroundStyle(Color(isError ? t.err : t.ok))
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 7)
        .background(Color(t.surface))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(isError ? t.err : t.ok).opacity(0.4)).frame(height: 1)
        }
    }

    private var pluginCatalogList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if filtered.isEmpty {
                    VStack(spacing: 6) {
                        Text("No matching plugins")
                            .font(StockAppearance.font(size: 13, weight: .semibold))
                            .foregroundStyle(Color(t.fg))
                        Text("Try clearing the filter or paste a manifest URL above.")
                            .font(StockAppearance.font(size: 11))
                            .foregroundStyle(Color(t.fgMuted))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                } else {
                    ForEach(filtered) { plugin in
                        pluginRow(plugin)
                    }
                }
            }
            .padding(.horizontal, Self.padding)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollClipDisabled(false)
        .clipped()
    }

    private func pluginRow(_ plugin: PluginManifest) -> some View {
        let installed = store.isInstalled(plugin.slug)
        let iconGlyph = plugin.icon ?? defaultIcon(for: plugin.kind)
        return HStack(spacing: 12) {
            NerdIcon(iconGlyph, size: 17)
                .foregroundStyle(Color(installed ? t.ok : t.accent))
                .frame(width: 28, height: 28)
                .background(Color(t.bg))
                .overlay { Rectangle().strokeBorder(Color(installed ? t.ok : t.borderInactive), lineWidth: 1) }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(plugin.name)
                        .font(StockAppearance.font(size: 13, weight: .bold))
                        .foregroundStyle(Color(t.fg))
                    Text(kindLabel(plugin.kind))
                        .font(StockAppearance.font(size: 9, weight: .bold))
                        .foregroundStyle(Color(t.accent))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .overlay { Rectangle().strokeBorder(Color(t.accent).opacity(0.6), lineWidth: 1) }
                    Text("v\(plugin.version) · @\(plugin.author)")
                        .font(StockAppearance.font(size: 10))
                        .foregroundStyle(Color(t.fgMuted))
                }
                Text(plugin.summary)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(t.fgMuted))
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if plugin.kind == .theme {
                let swatches = PluginStoreController.previewSwatches(colorsToml: plugin.colorsToml)
                if !swatches.isEmpty {
                    HStack(spacing: 2) {
                        ForEach(Array(swatches.enumerated()), id: \.offset) { _, hex in
                            Rectangle()
                                .fill(Color(uiColor(hex)))
                                .frame(width: 12, height: 12)
                                .overlay { Rectangle().strokeBorder(Color(t.fg).opacity(0.2), lineWidth: 0.5) }
                        }
                    }
                    .padding(.trailing, 4)
                }
            }

            Button {
                toggleInstall(plugin, currentlyInstalled: installed)
            } label: {
                Text(installed ? "Remove" : "Install")
                    .font(StockAppearance.font(size: 11, weight: .bold))
                    .foregroundStyle(Color(installed ? t.err : t.bg))
                    .frame(width: 78, height: 28)
                    .background(Color(installed ? t.bg : t.accent))
                    .overlay { Rectangle().strokeBorder(Color(installed ? t.err : t.accent), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .accessibilityIdentifier("plugin-action-\(plugin.slug)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(t.surface))
        .overlay { Rectangle().strokeBorder(Color(installed ? t.ok.withAlphaComponent(0.55) : t.borderInactive.withAlphaComponent(0.5)), lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plugin-row-\(plugin.slug)")
    }

    private var builtInModulesList: some View {
        let activeHost = wm.resolveHost()
        return ScrollView {
            VStack(spacing: 8) {
                builtInRow(
                    id: "workspace-preview",
                    icon: "󰖯",
                    title: "Workspace Hover Preview",
                    description: "Hover Waybar workspace pills (1–9) for live thumbnails and click-to-focus tile schematics.",
                    enabled: wm.workspacePreviewEnabled
                ) {
                    wm.setWorkspacePreviewEnabled(!wm.workspacePreviewEnabled)
                }

                builtInRow(
                    id: "emoji-shortcodes",
                    icon: "󰞅",
                    title: ":shortcode: Emoji Picker",
                    description: "Enable :shortcode: emoji completions and quick emoji lookup across OPad.",
                    enabled: wm.emojiShortcodesEnabled
                ) {
                    wm.setEmojiShortcodesEnabled(!wm.emojiShortcodesEnabled)
                }

                builtInRow(
                    id: "host-stats",
                    icon: "󰍛",
                    title: "Host Stats",
                    description: "Display live CPU, RAM, and disk load pills from your active SSH host on Waybar.",
                    enabled: wm.widgets.telemetryEnabled
                ) {
                    wm.widgets.setTelemetryEnabled(!wm.widgets.telemetryEnabled)
                }

                builtInRow(
                    id: "import-waybar",
                    icon: "󰒓",
                    title: "Import Host Waybar",
                    description: activeHost != nil
                        ? "Sync custom/* Waybar modules from \(activeHost!.name) into OPad's bar."
                        : "Configure an SSH host first to import its custom/* Waybar modules.",
                    enabled: activeHost?.waybarImport ?? false
                ) {
                    wm.toggleActiveHostWaybarImport()
                }
            }
            .padding(.horizontal, Self.padding)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollClipDisabled(false)
        .clipped()
    }

    private func builtInRow(
        id: String,
        icon: String,
        title: String,
        description: String,
        enabled: Bool,
        toggle: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            NerdIcon(icon, size: 17)
                .foregroundStyle(Color(enabled ? t.ok : t.fgMuted))
                .frame(width: 28, height: 28)
                .background(Color(t.bg))
                .overlay { Rectangle().strokeBorder(Color(enabled ? t.ok : t.borderInactive), lineWidth: 1) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(StockAppearance.font(size: 13, weight: .bold))
                    .foregroundStyle(Color(t.fg))
                Text(description)
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(t.fgMuted))
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(action: toggle) {
                Text(enabled ? "ON" : "OFF")
                    .font(StockAppearance.font(size: 11, weight: .bold))
                    .foregroundStyle(Color(enabled ? t.bg : t.fgMuted))
                    .frame(width: 64, height: 28)
                    .background(Color(enabled ? t.ok : t.bg))
                    .overlay { Rectangle().strokeBorder(Color(enabled ? t.ok : t.borderInactive), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .hoverEffectDisabled(true)
            .accessibilityIdentifier("plugin-builtin-\(id)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(t.surface))
        .overlay { Rectangle().strokeBorder(Color(enabled ? t.ok.withAlphaComponent(0.55) : t.borderInactive.withAlphaComponent(0.5)), lineWidth: 1) }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            NerdIcon("󰊤", size: 12)
                .foregroundStyle(Color(t.fgMuted))
            Text(PluginStoreController.submitPRFooter)
                .font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(t.fgMuted))
            Spacer()
            Text("\(store.installedSlugs.count) installed")
                .font(StockAppearance.font(size: 11, weight: .semibold))
                .foregroundStyle(Color(t.accent))
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 10)
    }

    private func toggleInstall(_ plugin: PluginManifest, currentlyInstalled: Bool) {
        urlFeedback = nil
        do {
            if currentlyInstalled {
                let result = try store.remove(plugin, in: wm.documents)
                wm.applyPluginRemove(plugin, result: result)
            } else {
                let result = try store.install(plugin, in: wm.documents)
                wm.applyPluginInstall(plugin, result: result)
            }
        } catch {
            urlFeedbackIsError = true
            urlFeedback = error.localizedDescription
        }
    }

    private func installFromEnteredURL() {
        let raw = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        isInstallingURL = true
        urlFeedback = nil
        Task {
            defer { isInstallingURL = false }
            do {
                let (manifest, result) = try await store.installFromURL(raw, in: wm.documents)
                wm.applyPluginInstall(manifest, result: result)
                urlInput = ""
                urlFeedbackIsError = false
                urlFeedback = "Installed \(manifest.name) from URL"
            } catch {
                urlFeedbackIsError = true
                urlFeedback = error.localizedDescription
            }
        }
    }

    private func defaultIcon(for kind: PluginKind) -> String {
        switch kind {
        case .theme: return "󰏘"
        case .widget: return "󰒓"
        case .webApp: return "󰖟"
        }
    }

    private func kindLabel(_ kind: PluginKind) -> String {
        switch kind {
        case .theme: return "THEME"
        case .widget: return "WIDGET"
        case .webApp: return "WEB APP"
        }
    }

    private func uiColor(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: 1
        )
    }
}
