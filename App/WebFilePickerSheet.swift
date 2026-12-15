import SwiftUI
import UIKit
import WebKit

/// Page-world `WKScriptMessageHandlerWithReply` for `WebFilePicker` (`opadFilePicker`).
@MainActor final class WebFilePickerBridge: NSObject, WKScriptMessageHandlerWithReply {
    var onPick: (WebFilePicker.Request, @escaping @MainActor @Sendable ([String: Any]) -> Void) -> Void

    init(onPick: @escaping (WebFilePicker.Request, @escaping @MainActor @Sendable ([String: Any]) -> Void) -> Void) {
        self.onPick = onPick
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let req = WebFilePicker.parse(message.body) else {
            replyHandler(["action": "system"], nil)
            return
        }
        onPick(req) { reply in
            replyHandler(reply, nil)
        }
    }
}

/// Manages the active Omarchy Folio attach modal when a WebView triggers `<input type="file">`.
@MainActor final class WebFilePickerController: ObservableObject {
    struct Session: Identifiable {
        let id = UUID()
        let request: WebFilePicker.Request
        let reply: @MainActor @Sendable ([String: Any]) -> Void
    }

    @Published var session: Session?
    @Published var exporting = false
    @Published var errorMessage: String?

    func present(_ request: WebFilePicker.Request, reply: @escaping @MainActor @Sendable ([String: Any]) -> Void) {
        if let existing = session {
            existing.reply(["action": "cancel"])
        }
        errorMessage = nil
        exporting = false
        session = Session(request: request, reply: reply)
    }

    func cancel() {
        guard let cur = session else { return }
        session = nil
        exporting = false
        errorMessage = nil
        cur.reply(["action": "cancel"])
    }

    func fallBackToSystem() {
        guard let cur = session else { return }
        session = nil
        exporting = false
        errorMessage = nil
        cur.reply(["action": "system"])
    }

    func attach(items: [FileItem], backend: FilesBackend) {
        guard let cur = session, !items.isEmpty, !exporting else { return }
        exporting = true
        errorMessage = nil
        Task { @MainActor in
            var encoded: [[String: Any]] = []
            for item in items where !item.isDirectory {
                do {
                    let exported: (url: URL, temporary: Bool)
                    if let photos = backend as? PhotosFilesBackend {
                        exported = try await photos.exportItem(item.path, convertHEICToJPEG: true)
                    } else {
                        exported = try await backend.exportItem(item.path)
                    }
                    defer {
                        if exported.temporary {
                            try? FileManager.default.removeItem(at: exported.url)
                        }
                    }
                    let attrs = try? FileManager.default.attributesOfItem(atPath: exported.url.path)
                    let size = (attrs?[.size] as? Int) ?? 0
                    if size > WebFilePicker.maxFileBytes {
                        self.exporting = false
                        self.errorMessage = "“\(item.name)” is over 48 MB — use System Picker… for large videos."
                        return
                    }
                    let data = try Data(contentsOf: exported.url)
                    if data.count > WebFilePicker.maxFileBytes {
                        self.exporting = false
                        self.errorMessage = "“\(item.name)” is over 48 MB — use System Picker… for large videos."
                        return
                    }
                    let outName = exported.url.lastPathComponent
                    encoded.append([
                        "name": outName,
                        "mime": PhotosVirtualPath.mimeType(for: outName),
                        "base64": data.base64EncodedString()
                    ])
                } catch {
                    self.exporting = false
                    self.errorMessage = error.localizedDescription
                    return
                }
            }
            self.session = nil
            self.exporting = false
            self.errorMessage = nil
            cur.reply(["action": "files", "files": encoded])
        }
    }
}

/// Omarchy-styled Folio attach sheet: Camera Roll (`Photos`), Local OPad folders, and SSH/SFTP hosts.
struct WebFilePickerModal: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var picker: WebFilePickerController
    let session: WebFilePickerController.Session

    @StateObject private var files: FilesController
    @State private var selectedPaths: [String] = []
    @State private var filterByAccept = true
    @State private var query = ""

    init(wm: WindowManager, picker: WebFilePickerController, session: WebFilePickerController.Session) {
        self.wm = wm
        self.picker = picker
        self.session = session
        _files = StateObject(wrappedValue: FilesController(documents: wm.documents))
    }

    private var theme: Theme { wm.theme }
    private var pane: FilesPaneState { files.panes[0] }
    private var isPhotos: Bool { PhotosVirtualPath.isPhotos(pane.location) }

    private var visibleItems: [FileItem] {
        let base = pane.items.filter { item in
            if item.isDirectory { return true }
            if filterByAccept && !session.request.accept.isEmpty {
                return WebFilePicker.matches(filename: item.name, accept: session.request.accept)
            }
            return true
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter { FileSearch.matches($0.name, query: q) }
    }

    private var selectedItems: [FileItem] {
        let map = Dictionary(uniqueKeysWithValues: pane.items.map { ($0.path, $0) })
        return selectedPaths.compactMap { map[$0] }.filter { !$0.isDirectory }
    }

    var body: some View {
        GeometryReader { geo in
            let w = min(880, max(320, geo.size.width - 48))
            let h = min(580, max(320, geo.size.height - 48))
            ZStack {
                PickerScrim(theme: theme) { picker.cancel() }
                VStack(spacing: 0) {
                    headerBar
                    Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
                    HStack(spacing: 0) {
                        sidebar
                        Rectangle().fill(Color(theme.borderInactive)).frame(width: 1)
                        contentPane
                    }
                    Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
                    footerBar
                }
                .frame(width: w, height: h)
                .background(Color(theme.bg))
                .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: ShellGeometry.borderWidth) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                files.attach(wm)
                if session.request.wantsImagesOnly || session.request.accept.lowercased().contains("image") || session.request.accept.lowercased().contains("video") {
                    files.panes[0].mode = .grid
                    files.go(0, .folder(PhotosVirtualPath.defaultLocation()))
                } else {
                    files.panes[0].mode = .grid
                    files.reload(0)
                }
            }
            .onDisappear { files.detach() }
            .onChange(of: wm.keyEvent?.0) {
                guard wm.keyEvent?.1 == "modal-escape" else { return }
                picker.cancel()
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("web-file-picker")
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            NerdIcon(BarGlyph.g(0xF02E9), size: 15).foregroundStyle(Color(theme.accent))
            Text("ATTACH FILE")
                .font(StockAppearance.font(size: 12, weight: .bold))
                .foregroundStyle(Color(theme.fg))
            Text(files.placeLabel(pane.nav.current))
                .font(StockAppearance.font(size: 12, weight: .regular))
                .foregroundStyle(Color(theme.fgMuted))
                .lineLimit(1)
                .truncationMode(.middle)
            if pane.nav.canGoBack {
                Button { selectedPaths.removeAll(); files.back(0) } label: {
                    NerdIcon(BarGlyph.g(0xF004D), size: 13).padding(.horizontal, 6).padding(.vertical, 3)
                }
                .foregroundStyle(Color(theme.fg))
            }
            if let loc = pane.location, loc.path != loc.root {
                Button { selectedPaths.removeAll(); files.up(0) } label: {
                    NerdIcon(BarGlyph.g(0xF005D), size: 13).padding(.horizontal, 6).padding(.vertical, 3)
                }
                .foregroundStyle(Color(theme.fg))
            }
            Spacer()
            TextField("Filter…", text: $query)
                .textFieldStyle(.plain)
                .font(StockAppearance.font(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(width: 150)
                .background(Color(theme.fg).opacity(0.08))
            if !session.request.accept.isEmpty {
                Button {
                    filterByAccept.toggle()
                } label: {
                    Text(filterByAccept ? "Matching" : "All Files")
                        .font(StockAppearance.font(size: 11, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color(theme.fg).opacity(filterByAccept ? 0.14 : 0.06))
                }
                .foregroundStyle(Color(theme.fg))
            }
            Button {
                files.panes[0].mode = pane.mode == .grid ? .list : .grid
            } label: {
                NerdIcon(BarGlyph.g(pane.mode == .grid ? 0xF0571 : 0xF02C1), size: 14)
                    .padding(.horizontal, 6).padding(.vertical, 4)
            }
            .foregroundStyle(Color(theme.fg))
            Button { picker.fallBackToSystem() } label: {
                Text("System Picker…")
                    .font(StockAppearance.font(size: 11, weight: .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color(theme.fg).opacity(0.09))
            }
            .foregroundStyle(Color(theme.fg))
            .accessibilityIdentifier("web-file-picker-system")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                let entries = files.sidebar.filter { $0.target != .addFolder }
                ForEach(Array(entries.enumerated()), id: \.offset) { idx, entry in
                    if idx == 0 || entries[idx - 1].section != entry.section {
                        Text(entry.section.uppercased())
                            .font(StockAppearance.font(size: 10, weight: .bold))
                            .foregroundStyle(Color(theme.fgMuted))
                            .padding(.top, idx == 0 ? 4 : 10)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)
                    }
                    let active = isEntryActive(entry)
                    Button {
                        selectedPaths.removeAll()
                        files.choose(entry)
                    } label: {
                        HStack(spacing: 8) {
                            NerdIcon(entry.glyph, size: 14)
                                .foregroundStyle(Color(active ? theme.accent : theme.fgMuted))
                                .frame(width: 18)
                            Text(entry.title)
                                .font(StockAppearance.font(size: 12, weight: active ? .bold : .regular))
                                .foregroundStyle(Color(theme.fg))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(active ? Color(theme.accent).opacity(0.18) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(width: 176)
        .scrollClipDisabled(false)
        .clipped()
        .background(Color(theme.bg).opacity(0.6))
    }

    private func isEntryActive(_ entry: FilesSidebarEntry) -> Bool {
        switch entry.target {
        case .place(let p): return pane.nav.current == p
        case .host(let id): return pane.location?.host == id
        case .addFolder: return false
        }
    }

    private var contentPane: some View {
        Group {
            if pane.loading && visibleItems.isEmpty {
                VStack(spacing: 8) {
                    ProgressView().tint(Color(theme.accent))
                    Text("Loading…").font(StockAppearance.font(size: 12)).foregroundStyle(Color(theme.fgMuted))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = pane.error {
                VStack(spacing: 8) {
                    Text(err).font(StockAppearance.font(size: 13, weight: .medium)).foregroundStyle(Color(theme.fg))
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                    Button("Use System Picker…") { picker.fallBackToSystem() }
                        .font(StockAppearance.font(size: 12, weight: .bold))
                        .foregroundStyle(Color(theme.accent))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleItems.isEmpty {
                Text("No matching files in this folder.")
                    .font(StockAppearance.font(size: 13))
                    .foregroundStyle(Color(theme.fgMuted))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if pane.mode == .grid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 128), spacing: 8)], spacing: 8) {
                        ForEach(visibleItems) { item in
                            let isSel = selectedPaths.contains(item.path)
                            FilesGridCell(
                                files: files,
                                item: item,
                                local: pane.location?.isRemote != true,
                                photos: isPhotos,
                                selected: isSel,
                                active: true,
                                theme: theme
                            )
                            .overlay(alignment: .topTrailing) {
                                if isSel {
                                    Text("✓")
                                        .font(StockAppearance.font(size: 11, weight: .bold))
                                        .foregroundStyle(Color(theme.bg))
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(Color(theme.accent))
                                }
                            }
                            .onTapGesture(count: 2) { handleDoubleTap(item) }
                            .onTapGesture(count: 1) { handleTap(item) }
                        }
                    }
                    .padding(10)
                }
                .scrollClipDisabled(false)
                .clipped()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visibleItems) { item in
                            let isSel = selectedPaths.contains(item.path)
                            HStack(spacing: 10) {
                                NerdIcon(FilesRow.glyph(item), size: 15)
                                    .foregroundStyle(Color(item.isDirectory ? theme.accent : theme.fgMuted))
                                    .frame(width: 20)
                                Text(item.name)
                                    .font(StockAppearance.font(size: 13, weight: isSel ? .semibold : .regular))
                                    .foregroundStyle(Color(theme.fg))
                                    .lineLimit(1)
                                Spacer()
                                if !item.isDirectory, let sz = item.size, sz > 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file))
                                        .font(StockAppearance.font(size: 11))
                                        .foregroundStyle(Color(theme.fgMuted))
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(isSel ? Color(theme.accent).opacity(0.22) : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { handleDoubleTap(item) }
                            .onTapGesture(count: 1) { handleTap(item) }
                        }
                    }
                    .padding(6)
                }
                .scrollClipDisabled(false)
                .clipped()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleTap(_ item: FileItem) {
        if item.isDirectory {
            selectedPaths.removeAll()
            if let loc = pane.location {
                files.go(0, .folder(FileLocation(host: loc.host, root: loc.root, path: item.path)))
            }
            return
        }
        if session.request.multiple {
            if let idx = selectedPaths.firstIndex(of: item.path) {
                selectedPaths.remove(at: idx)
            } else {
                selectedPaths.append(item.path)
            }
        } else {
            selectedPaths = [item.path]
        }
    }

    private func handleDoubleTap(_ item: FileItem) {
        if item.isDirectory {
            handleTap(item)
            return
        }
        selectedPaths = [item.path]
        picker.attach(items: [item], backend: files.backend(pane.location))
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let err = picker.errorMessage {
                Text(err).font(StockAppearance.font(size: 11, weight: .medium)).foregroundStyle(Color(theme.err)).lineLimit(1)
            } else if picker.exporting {
                ProgressView().scaleEffect(0.75).tint(Color(theme.accent))
                Text("Preparing attachment…").font(StockAppearance.font(size: 12)).foregroundStyle(Color(theme.fgMuted))
            } else if selectedItems.isEmpty {
                Text(session.request.multiple ? "Select one or more files (double-click to attach)" : "Select a file (double-click to attach)")
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.fgMuted))
            } else {
                Text(selectedItems.count == 1 ? selectedItems[0].name : "\(selectedItems.count) files selected")
                    .font(StockAppearance.font(size: 12, weight: .semibold))
                    .foregroundStyle(Color(theme.fg))
                    .lineLimit(1)
            }
            Spacer()
            Button("Cancel") { picker.cancel() }
                .font(StockAppearance.font(size: 12, weight: .medium))
                .foregroundStyle(Color(theme.fgMuted))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color(theme.fg).opacity(0.08))
            Button(selectedItems.count > 1 ? "Attach (\(selectedItems.count))" : "Attach") {
                picker.attach(items: selectedItems, backend: files.backend(pane.location))
            }
            .disabled(selectedItems.isEmpty || picker.exporting)
            .font(StockAppearance.font(size: 12, weight: .bold))
            .foregroundStyle(Color(theme.bg))
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(Color(theme.accent).opacity(selectedItems.isEmpty || picker.exporting ? 0.35 : 1))
            .accessibilityIdentifier("web-file-picker-attach")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
