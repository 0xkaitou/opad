import SwiftUI
import SwiftTerm
import UniformTypeIdentifiers

struct Theme: Identifiable, Equatable {
    let id: String
    let name: String
    let palette: OmarchyPalette
    var hostStorageID: String? = nil
    /// Per-theme `hyprland.lua` border overrides (empty for most themes).
    var borders: HyprlandBorderStyle = .none
    var isLight: Bool { palette.light }
    var radius: CGFloat { borders.rounding ?? 0 }
    var bg: UIColor { color("background") }
    var surface: UIColor { color("lighter_background") }
    var borderInactive: UIColor { color("muted") }
    var borderActive: UIColor { accent }
    /// Window border while unfocused: the theme's `inactive_border_color`, else stock `rgba(595959aa)`
    /// (neutral grey at 67% alpha, composited over the wallpaper), never the palette `muted`.
    var windowBorderInactive: UIColor {
        let c = borders.inactive ?? HyprlandBorderStyle.stockInactive
        return rgb(Int(c.rgb)).withAlphaComponent(CGFloat(c.alpha))
    }
    /// Focused window border: the theme's solid or gradient override, else the accent.
    var windowBorderActive: AnyShapeStyle {
        guard let colors = borders.active, let first = colors.first else { return AnyShapeStyle(Color(borderActive)) }
        let swiftColors = colors.map { Color(rgb(Int($0.rgb)).withAlphaComponent(CGFloat($0.alpha))) }
        guard swiftColors.count > 1 else { return AnyShapeStyle(swiftColors[0]) }
        _ = first
        // Hyprland angle is measured counter-clockwise from +x; 45° runs from bottom-left to top-right.
        let radians = (borders.angle ?? 45) * .pi / 180
        let dx = cos(radians) / 2, dy = -sin(radians) / 2
        return AnyShapeStyle(LinearGradient(colors: swiftColors,
                                            startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
                                            endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy)))
    }
    /// A flat colour for edge-only chrome (titlebar sides) when a gradient is set: the first stop.
    var windowBorderActiveSolid: UIColor {
        guard let c = borders.active?.first else { return borderActive }
        return rgb(Int(c.rgb)).withAlphaComponent(CGFloat(c.alpha))
    }
    var fg: UIColor { color("foreground") }
    /// Secondary text: upstream dark_foreground, nudged toward foreground until 4.5:1 on bg and surface.
    var fgMuted: UIColor {
        let v = palette.values.mapValues { Int($0) }
        return rgb(ThemeContrast.legible(v["dark_foreground"]!, anchor: v["foreground"]!, on: [v["background"]!, v["lighter_background"]!], minimum: 4.5))
    }
    /// Accent used for text/icons: upstream accent, nudged to at least 3:1 on bg.
    var accent: UIColor {
        let v = palette.values.mapValues { Int($0) }
        return rgb(ThemeContrast.legible(v["accent"]!, anchor: v["foreground"]!, on: [v["background"]!], minimum: 3))
    }
    private func rgb(_ v: Int) -> UIColor { UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
    var ok: UIColor { color("green") }
    var warn: UIColor { color("yellow") }
    var err: UIColor { color("red") }
    /// One of the theme's 16 ANSI colours (0 black … 7 white, 8–15 bright).
    func ansi(_ index: Int) -> UIColor {
        let rgb = palette.ansi.indices.contains(index) ? palette.ansi[index] : palette.values["foreground"]!
        return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private func color(_ key: String) -> UIColor {
        let rgb = palette.values[key]!
        return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    @MainActor func apply(to terminal: TerminalView) {
        terminal.nativeBackgroundColor = bg
        terminal.nativeForegroundColor = fg
        terminal.caretColor = color("cursor")
        terminal.caretTextColor = bg
        terminal.selectedTextBackgroundColor = color("selection")
        terminal.selectedTextForegroundColor = palette.values["selection_foreground"] == nil ? fg : color("selection_foreground")
        terminal.installColors(palette.ansi.map {
            SwiftTerm.Color(red: UInt16($0 >> 16) * 257, green: UInt16($0 >> 8 & 255) * 257, blue: UInt16($0 & 255) * 257)
        })
    }
    private static func themes(in directory: URL, source: String) -> [Theme] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return folders.compactMap { folder in
            guard let text = try? read(folder.appendingPathComponent("colors.toml")),
                  let palette = try? OmarchyPalette(text) else { return nil }
            let slug = folder.lastPathComponent
            if source == "host" {
                guard slug.count == 64, slug.allSatisfy(\.isHexDigit),
                      let alias = try? String(contentsOf:folder.appending(path:"alias"),encoding:.utf8) else { return nil }
                return Theme(id:"host:" + alias,name:"Host · " + alias,palette:palette,hostStorageID:slug)
            }
            let title = slug.replacingOccurrences(of: "-", with: " ").capitalized
            let name = source == "user" && stock.contains(where: { $0.name == title }) ? title + " (Imported)" : title
            var theme = Theme(id: source + ":" + slug, name: name, palette: palette)
            if source == "builtin", let lua = try? String(contentsOf: folder.appendingPathComponent("hyprland.lua"), encoding: .utf8) {
                theme.borders = HyprlandBorderStyle.parse(lua)
            }
            return theme
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private static func read(_ file: URL) throws -> String {
        let bytes = try FileHandle(forReadingFrom: file)
        defer { try? bytes.close() }
        let limit = 256 * 1024
        let data = try bytes.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit, let text = String(data: data, encoding: .utf8) else {
            throw OmarchyPalette.Invalid(message: "Use a UTF-8 colors.toml file up to 256 KiB.")
        }
        return text
    }
    private static let stock = themes(in: Bundle.main.bundleURL.appendingPathComponent("Themes"), source: "builtin")
    private static var userDirectory: URL { URL.documentsDirectory.appendingPathComponent("Themes", isDirectory: true) }
    private static var imported = themes(in: userDirectory, source: "user")
    static var hostDirectory: URL { URL.applicationSupportDirectory.appending(path: "HostThemes") }
    private static func hostThemes() -> [Theme] {
        let themes = themes(in: hostDirectory, source: "host")
        let counts = Dictionary(grouping: themes, by: \.id)
        return themes.map { theme in
            guard counts[theme.id, default: []].count > 1, let key = theme.hostStorageID else { return theme }
            return Theme(id: theme.id + "-" + key.prefix(8), name: theme.name + " · " + key.prefix(8), palette: theme.palette, hostStorageID: key)
        }
    }
    private static var hosts = hostThemes()
    static var all: [Theme] { stock + imported + hosts }
    static func refresh(userDirectory: URL? = nil) { imported = themes(in: userDirectory ?? Self.userDirectory, source: "user"); hosts = hostThemes() }
    static func current(_ value: String) -> Theme {
        if let theme = all.first(where: { $0.id == value || $0.name.caseInsensitiveCompare(value) == .orderedSame || $0.id == "builtin:" + value }) {
            return theme
        }
        guard let theme = stock.first(where: { $0.id == "builtin:tokyo-night" }) else { preconditionFailure("Bundled Tokyo Night theme missing") }
        return theme
    }
    static func importFile(_ url: URL) throws -> Theme {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let folder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let file = folder ? url.appendingPathComponent("colors.toml") : url
        guard file.pathExtension.lowercased() == "toml" else { throw OmarchyPalette.Invalid(message: "Choose colors.toml or its theme folder.") }
        let text = try read(file)
        _ = try OmarchyPalette(text)
        let base = file.lastPathComponent.lowercased() == "colors.toml" ? file.deletingLastPathComponent().lastPathComponent : file.deletingPathExtension().lastPathComponent
        let slug = base.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        let stem = slug.isEmpty ? "imported" : String(slug.prefix(100))
        var name = stem
        var count = 1
        while FileManager.default.fileExists(atPath: userDirectory.appendingPathComponent(name).path) {
            let existing = userDirectory.appendingPathComponent(name).appendingPathComponent("colors.toml")
            if let old = try? read(existing), old == text { break }
            count += 1; name = "\(stem)-\(count)"
        }
        let directory = userDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: directory.appendingPathComponent("colors.toml"), options: .atomic)
        refresh()
        return current("user:" + name)
    }
}
struct ThemeImportButton: View {
    var onImport: (Theme) -> Void
    @State private var picking = false
    @State private var error: String?
    var body: some View {
        Button("Import theme…") { picking = true }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, UTType(filenameExtension: "toml") ?? .data], allowsMultipleSelection: false) { result in
                do {
                    guard let url = try result.get().first else { return }
                    onImport(try Theme.importFile(url))
                } catch let failure as NSError {
                    if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError { error = failure.localizedDescription }
                }
            }
            .alert("Theme import", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
    }
}
