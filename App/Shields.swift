import SwiftUI
import WebKit

/// Every content-rule list a tile gets: the built-in MIT shield (ready from the first launch, offline) plus the
/// compiled community filter-list shards from `FilterListUpdater`. Lists are attached per tile controller and
/// detached for sites the user switched Shields off on, and for local/tailnet/sign-in hosts.
@MainActor final class ContentBlockerStore {
    static let shared = ContentBlockerStore()
    private(set) var list: WKContentRuleList?
    private(set) var filterLists: [WKContentRuleList] = []
    private var waiting: [(WKContentRuleList?) -> Void] = []
    private var started = false
    private var failed = false
    /// The cached compiled filter shards were looked up (or there are none yet), so restored tiles can load.
    private var filtersSettled = false
    private var ready: Bool { (list != nil || failed) && filtersSettled }
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    /// Whether each controller currently carries the lists.
    private let attached = NSMapTable<WKUserContentController, NSNumber>.weakToStrongObjects()

    var allLists: [WKContentRuleList] { (list.map { [$0] } ?? []) + filterLists }

    /// Start the lookup/compile early so the first web tile never waits.
    func prepare() {
        guard !started else { return }
        started = true
        guard let store = WKContentRuleListStore.default() else { finish(nil); return }
        let id = ContentBlockerRules.identifier
        store.lookUpContentRuleList(forIdentifier: id) { [weak self] found, _ in
            if let found { self?.finish(found); return }
            store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: ContentBlockerRules.encodedRules()) { compiled, error in
                if let error { NSLog("OPad shield: rule list failed to compile: \(error.localizedDescription)") }
                self?.finish(compiled)
            }
        }
        FilterListUpdater.shared.start()
    }

    private func finish(_ list: WKContentRuleList?) {
        self.list = list
        failed = list == nil
        flush()
    }

    /// `FilterListUpdater` found (or failed to find) its cached shards; a first download never holds tiles back.
    func filtersDidSettle() {
        guard !filtersSettled else { return }
        filtersSettled = true
        flush()
    }

    private func flush() {
        guard ready else { return }
        let pending = waiting
        waiting.removeAll()
        pending.forEach { $0(list) }
    }

    /// Attach to a tile's controller (respecting the toggle), then run `ready`. At launch it waits (at most 3 s) for
    /// the built-in list and the cached filter shards, so restored tiles never load their page unfiltered.
    func attach(to controller: WKUserContentController, ready: @escaping () -> Void) {
        controllers.add(controller)
        let apply: (WKContentRuleList?) -> Void = { [weak self, weak controller] _ in
            guard let self, let controller else { return }
            self.set(controller, on: self.attached.object(forKey: controller)?.boolValue ?? ContentBlockerRules.isEnabled(), force: true)
        }
        if self.ready { apply(list); ready(); return }
        prepare()
        var done = false
        waiting.append { list in
            guard !done else { return }
            done = true
            apply(list)
            ready()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard !done else { return }
            done = true
            ready()
            // A late compile still protects the next navigation.
            self.waiting.append { list in apply(list) }
        }
    }

    /// Main-frame navigation to `host`: attach or detach this tile's lists for that site. Returns the new state.
    @discardableResult func apply(to controller: WKUserContentController, host: String?) -> Bool {
        let on = ShieldsSettings.isOn(for: host)
        set(controller, on: on)
        return on
    }

    func isOn(_ controller: WKUserContentController) -> Bool {
        attached.object(forKey: controller)?.boolValue ?? ContentBlockerRules.isEnabled()
    }

    private func set(_ controller: WKUserContentController, on: Bool, force: Bool = false) {
        guard force || attached.object(forKey: controller)?.boolValue != on else { return }
        attached.setObject(NSNumber(value: on), forKey: controller)
        controller.removeAllContentRuleLists()
        if on { allLists.forEach(controller.add) }
    }

    /// Settings toggle: apply to every open tile immediately.
    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: ContentBlockerRules.preferenceKey)
        for controller in controllers.allObjects { set(controller, on: enabled) }
    }

    /// New compiled filter lists: swap them into every tile that has Shields up.
    func install(filterLists: [WKContentRuleList]) {
        self.filterLists = filterLists
        for controller in controllers.allObjects where isOn(controller) { set(controller, on: true, force: true) }
    }
}

/// Downloads the community filter lists (`FilterListCatalog`), converts them with `AdblockListParser`, drops cosmetic
/// selectors this WebKit can't parse, and compiles ≤35k-rule shards into `WKContentRuleListStore`. Compiled shards
/// are cached by WebKit across launches; lists refresh every 7 days or on demand.
@MainActor final class FilterListUpdater: ObservableObject {
    static let shared = FilterListUpdater()
    static let identifierPrefix = "opad-filters-"

    struct Meta: Codable, Equatable {
        var fingerprint: String
        var shards: Int
        var rules: Int
        var updated: Date
        /// `AdblockListParser.version` the shards were built with; a newer converter re-downloads and rebuilds.
        var version: Int?
    }

    @Published private(set) var meta: Meta?
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    /// Lists with a valid cached copy on disk; the popover shows it as "n/N lists".
    @Published private(set) var cachedCount = 0
    private var started = false
    private var lastTopUp = Date.distantPast
    var session: URLSession = .shared
    var sources: [FilterListSource] = FilterListCatalog.sources
    var directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ContentBlockers", isDirectory: true)
    }()
    private var metaURL: URL { directory.appendingPathComponent("meta.json") }
    private func listURL(_ id: String) -> URL { directory.appendingPathComponent(id + ".txt") }

    var ruleCount: Int { meta?.rules ?? 0 }
    var totalLists: Int { sources.count }

    /// Sources with no valid, non-empty cached text. A partial first download used to be stamped "fresh" and then
    /// ignored for a week; anything listed here is fetched again at launch and on foreground.
    func missingSources() -> [FilterListSource] {
        sources.filter { source in
            guard let text = try? String(contentsOf: listURL(source.id), encoding: .utf8) else { return true }
            return !text.contains("\n")
        }
    }

    private func refreshCoverage() { cachedCount = sources.count - missingSources().count }

    /// Re-fetch only the missing lists (cooldown so an offline iPad doesn't spin), then rebuild with all cached lists.
    func topUpIfMissing(cooldown: TimeInterval = 60) async {
        guard !busy, !missingSources().isEmpty, Date().timeIntervalSince(lastTopUp) >= cooldown else { return }
        lastTopUp = Date()
        await update(onlyMissing: true)
    }

    /// Load the cached shards, then refresh in the background when they are missing or a week old.
    func start() {
        guard !started else { return }
        started = true
        meta = (try? Data(contentsOf: metaURL)).flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
        refreshCoverage()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.topUpIfMissing() }
        }
        if meta == nil { ContentBlockerStore.shared.filtersDidSettle() }
        Task {
            var loaded = false
            var refreshed = false
            if let meta { loaded = await loadCompiled(meta) }
            ContentBlockerStore.shared.filtersDidSettle()
            if let meta, loaded {
                if meta.version != AdblockListParser.version || Date().timeIntervalSince(meta.updated) > FilterListCatalog.refreshInterval {
                    await update(); refreshed = true
                }
            } else if cachedTexts() != nil {
                await rebuild(from: cachedTexts()!, fetched: meta?.updated ?? Date())
                if let meta, Date().timeIntervalSince(meta.updated) > FilterListCatalog.refreshInterval { await update(); refreshed = true }
            } else {
                await update(); refreshed = true
            }
            // A fresh-looking meta can still cover only some lists (failed first download): self-heal.
            if !refreshed { await topUpIfMissing(cooldown: 0) }
            // Lists were saved but the rebuild never finished (app killed mid-compile): rebuild from disk.
            if let texts = cachedTexts(), let current = self.meta, !busy,
               FilterListCatalog.fingerprint(texts) != current.fingerprint {
                busy = true
                defer { busy = false }
                await rebuild(from: texts, fetched: current.updated)
            }
        }
    }

    private func identifier(_ fingerprint: String, _ index: Int) -> String { Self.identifierPrefix + fingerprint + "-\(index)" }

    private func loadCompiled(_ meta: Meta) async -> Bool {
        guard let store = WKContentRuleListStore.default(), meta.shards > 0 else { return false }
        var lists: [WKContentRuleList] = []
        for index in 0..<meta.shards {
            guard let list = try? await store.contentRuleList(forIdentifier: identifier(meta.fingerprint, index)) else { return false }
            lists.append(list)
        }
        ContentBlockerStore.shared.install(filterLists: lists)
        status = "\(meta.rules.formatted()) rules"
        return true
    }

    private func cachedTexts() -> [String]? {
        let texts = sources.compactMap { try? String(contentsOf: listURL($0.id), encoding: .utf8) }
        return texts.isEmpty ? nil : texts
    }

    /// Fetch every list (with its `!#include`s), keep the previous copy of any that fails, then rebuild if changed.
    func update(onlyMissing: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        status = "Downloading filter lists…"
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var fetched = 0
        let wanted = onlyMissing ? missingSources() : sources
        await withTaskGroup(of: (String, String?).self) { group in
            for source in wanted {
                group.addTask { [session] in (source.id, await Self.downloadWithRetry(source.url, session: session)) }
            }
            for await (id, text) in group {
                guard let text else { continue }
                fetched += 1
                try? text.write(to: listURL(id), atomically: true, encoding: .utf8)
            }
        }
        refreshCoverage()
        guard let texts = cachedTexts() else { status = "Couldn’t download filter lists"; return }
        let fingerprint = FilterListCatalog.fingerprint(texts)
        if var meta, meta.fingerprint == fingerprint, await loadCompiled(meta) {
            meta.updated = Date()
            save(meta)
            status = "\(meta.rules.formatted()) rules · up to date"
            return
        }
        await rebuild(from: texts, fetched: Date())
        if fetched < wanted.count { status += " · \(wanted.count - fetched) list(s) failed, will retry" }
    }

    /// One automatic retry after a second for transient failures.
    nonisolated static func downloadWithRetry(_ url: URL, session: URLSession, delay: Duration = .seconds(1)) async -> String? {
        if let text = await download(url, session: session) { return text }
        try? await Task.sleep(for: delay)
        return await download(url, session: session)
    }

    nonisolated static func download(_ url: URL, session: URLSession, depth: Int = 0) async -> String? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("OPad", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              var text = String(data: data, encoding: .utf8), text.contains("\n") else { return nil }
        if depth == 0 {
            for file in AdblockListParser.includes(in: text) {
                guard let included = FilterListCatalog.includeURL(file, relativeTo: url),
                      let body = await download(included, session: session, depth: 1) else { continue }
                text += "\n" + body
            }
        }
        return text
    }

    private func rebuild(from texts: [String], fetched: Date) async {
        guard let store = WKContentRuleListStore.default() else { return }
        status = "Converting filter lists…"
        let fingerprint = FilterListCatalog.fingerprint(texts)
        let parsed = await Task.detached(priority: .utility) { AdblockListParser.parse(texts) }.value
        NSLog("OPad shields: parsed \(parsed.selectors.count) selectors")
        let invalid = await SelectorValidator.invalid(Array(parsed.selectors))
        NSLog("OPad shields: validated, \(invalid.count) rejected")
        let shards = await Task.detached(priority: .utility) { () -> [String] in
            AdblockListParser.shards(AdblockListParser.assemble(parsed, rejecting: invalid)).map(AdblockListParser.encode)
        }.value
        var lists: [WKContentRuleList] = []
        var rules = 0
        for (index, json) in shards.enumerated() {
            status = "Compiling filters \(index + 1)/\(shards.count)…"
            do {
                let list = try await store.compileContentRuleList(forIdentifier: identifier(fingerprint, index), encodedContentRuleList: json)
                if let list { lists.append(list) }
                rules += json.components(separatedBy: "\"trigger\"").count - 1
            } catch {
                NSLog("OPad shields: shard \(index) failed to compile: \(error.localizedDescription)")
            }
        }
        guard !lists.isEmpty else { status = "Filter lists failed to compile"; return }
        ContentBlockerStore.shared.install(filterLists: lists)
        let meta = Meta(fingerprint: fingerprint, shards: lists.count, rules: rules, updated: fetched, version: AdblockListParser.version)
        save(meta)
        status = "\(rules.formatted()) rules"
        await removeStale(keeping: fingerprint)
    }

    private func save(_ meta: Meta) {
        self.meta = meta
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(meta) { try? data.write(to: metaURL, options: .atomic) }
    }

    private func removeStale(keeping fingerprint: String) async {
        guard let store = WKContentRuleListStore.default(),
              let ids = await store.availableIdentifiers() else { return }
        for id in ids where id.hasPrefix(Self.identifierPrefix) && !id.hasPrefix(Self.identifierPrefix + fingerprint + "-") {
            try? await store.removeContentRuleList(forIdentifier: id)
        }
    }
}

/// Finds cosmetic selectors WebKit rejects (one bad selector would void a whole 200-selector batch).
@MainActor enum SelectorValidator {
    static func invalid(_ selectors: [String]) async -> Set<String> {
        guard !selectors.isEmpty else { return [] }
        let config = WKWebViewConfiguration()
        EditMenuQuiet.configure(config)
        let web = WKWebView(frame: .zero, configuration: config)
        let script = """
        const bad = [];
        for (const s of selectors) { try { document.querySelector(s); } catch (e) { bad.push(s); } }
        return bad;
        """
        // Never let a stuck web process hold the whole rebuild: give up after 20 s and keep every selector.
        let result: Any? = await withCheckedContinuation { (continuation: CheckedContinuation<Any?, Never>) in
            var done = false  // main-actor only: the first of the script and the timer wins
            Task { @MainActor in
                let value = try? await web.callAsyncJavaScript(script, arguments: ["selectors": selectors], contentWorld: .defaultClient)
                if !done { done = true; continuation.resume(returning: value) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20))
                if !done { done = true; continuation.resume(returning: nil) }
            }
        }
        return Set(result as? [String] ?? [])
    }
}

private extension WKContentRuleListStore {
    func availableIdentifiers() async -> [String]? {
        await withCheckedContinuation { continuation in getAvailableContentRuleListIdentifiers { continuation.resume(returning: $0) } }
    }
}

/// Per-page Shields counts shown in the popover.
struct ShieldStats: Equatable {
    var ads = 0
    var popups = 0
    var params = 0
    var total: Int { ads + popups + params }
}

/// The address bar's Shields popover: sharp 0px, 1px accent border, 24pt targets.
struct ShieldsPopover: View {
    @ObservedObject var chrome: BrowserChromeState
    @ObservedObject var updater = FilterListUpdater.shared
    let theme: Theme
    let host: String?
    let siteOn: Bool
    var toggleSite: () -> Void
    /// Origin key of the page in front (scheme://host[:port]) for the remembered mic/camera row.
    var mediaOrigin: String?
    private let store = WebMediaPermissionStore.shared
    @State private var mediaTick = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // R24b w-NEW-3: the action never truncates; the host takes its own full-width line below and wraps.
            HStack(spacing: 8) {
                NerdIcon(BarGlyph.shield).foregroundStyle(Color(siteOn ? theme.accent : theme.fgMuted))
                Text(siteOn ? "Shields UP" : "Shields DOWN").font(StockAppearance.font(size: 13, weight: .semibold))
                    .lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                Button(action: toggleSite) {
                    Text(siteOn ? "Turn off for site" : "Turn on").lineLimit(1).fixedSize()
                        .padding(.horizontal, 8).frame(minHeight: 24)
                        .overlay { Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: 1) }
                }
                .buttonStyle(.plain)
                .disabled(ShieldsSettings.isExempt(host) || !ContentBlockerRules.isEnabled())
                .accessibilityIdentifier("shields-site-toggle")
            }
            Text(host ?? "this page").foregroundStyle(Color(theme.fgMuted))
                .lineLimit(ShieldsPopoverLayout.hostLines).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            row("Ads & trackers blocked", chrome.stats.ads)
            row("Popups & redirects blocked", chrome.stats.popups)
            row("Tracking parameters removed", chrome.stats.params)
            Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Filter lists").foregroundStyle(Color(theme.fgMuted))
                    // Full-size text that wraps to two lines rather than shrinking to ~8 pt (R24 P2).
                    Text(updater.busy ? updater.status : listSummary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button { Task { await updater.update() } } label: {
                    Text("Update").padding(.horizontal, 8).frame(minHeight: 24)
                        .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
                }
                .buttonStyle(.plain).disabled(updater.busy)
                .accessibilityIdentifier("shields-update-lists")
            }
            if let origin = mediaOrigin, store.hasDecisions(origin: origin) {
                Rectangle().fill(Color(theme.borderInactive)).frame(height: 1)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mic & camera").foregroundStyle(Color(theme.fgMuted))
                        Text("Remembered for this site").lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    Button { store.revoke(origin: origin); mediaTick += 1 } label: {
                        Text("Reset").padding(.horizontal, 8).frame(minHeight: 24)
                            .overlay { Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("shields-reset-media")
                }
            }
            if ShieldsSettings.isExempt(host) {
                Text("Local, tailnet and sign-in pages are never filtered.").foregroundStyle(Color(theme.fgMuted))
            }
        }
        .font(StockAppearance.font(size: 11))
        .foregroundStyle(Color(theme.fg))
        .padding(12)
        // Up to 320 pt, never wider than the tile it opens in (a 290 pt float clipped it).
        .frame(maxWidth: 320, alignment: .leading)
        .background(Color(theme.bg))
        .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shields-popover")
    }

    private var listSummary: String {
        guard let meta = updater.meta else { return updater.status.isEmpty ? "Built-in list only" : updater.status }
        if updater.busy { return "\(updater.cachedCount)/\(updater.totalLists) lists — updating…" }
        return "\(meta.rules.formatted()) rules (\(updater.cachedCount)/\(updater.totalLists) lists) · updated \(meta.updated.formatted(.relative(presentation: .named)))"
    }

    private func row(_ label: String, _ count: Int) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text("\(count)").monospacedDigit().foregroundStyle(Color(count > 0 ? theme.accent : theme.fgMuted))
        }
    }
}

/// Settings › Browser: forget every remembered mic/camera choice.
struct WebMediaSettings: View {
    let theme: Theme
    @State private var count = WebMediaPermissionStore.shared.grantedOrigins().count
    var body: some View {
        SettingsActionRow {
            Text(count == 0 ? "No sites remembered for mic or camera" : "Mic/camera remembered for \(count) site\(count == 1 ? "" : "s")")
                .foregroundStyle(Color(theme.fgMuted))
        } action: {
            Button { WebMediaPermissionStore.shared.clearAll(); count = 0 } label: { Text("Reset site mic/camera permissions") }
                .frame(minHeight: 24).disabled(count == 0)
                .accessibilityIdentifier("settings-reset-media")
        }
    }
}

/// Settings › Browser: forget the remembered notification choices, and clear every site's cookies, storage and cache.
struct WebsiteDataSettings: View {
    let theme: Theme
    @State private var notificationSites = WebNotificationPermissionStore.shared.origins().count
    @State private var confirming = false
    @State private var status = ""
    var body: some View {
        SettingsActionRow {
            Text(notificationSites == 0 ? "No sites remembered for notifications"
                 : "Notifications allowed or blocked for \(notificationSites) site\(notificationSites == 1 ? "" : "s")")
                .foregroundStyle(Color(theme.fgMuted))
        } action: {
            Button { WebNotificationPermissionStore.shared.clearAll(); notificationSites = 0 } label: {
                Text("Reset site notification permissions")
            }
            .frame(minHeight: 24).disabled(notificationSites == 0)
            .accessibilityIdentifier("settings-reset-notifications")
        }
        SettingsActionRow {
            Text(status.isEmpty ? "Cookies, sign-ins, site storage and cache for every web tile" : status)
                .foregroundStyle(Color(theme.fgMuted))
        } action: {
            Button { confirming = true } label: { Text("Clear Website Data") }
                .frame(minHeight: 24)
                .accessibilityIdentifier("settings-clear-website-data")
                .confirmationDialog("Clear all website data?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Clear Website Data", role: .destructive) {
                        status = "Clearing…"
                        Task { @MainActor in
                            await WebsiteDataCleaner.clear(WKWebsiteDataStore.default())
                            status = "Website data cleared"
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Signs you out of every site in every web tile and removes their saved data. This cannot be undone.")
                }
        }
    }
}

/// Removes every kind of website data (cookies, local and session storage, IndexedDB, service workers, caches) from a store.
enum WebsiteDataCleaner {
    @MainActor static func clear(_ store: WKWebsiteDataStore) async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

/// Settings › Browser: custom domains allowed to open popups / new tiles on user click.
struct PopupAllowlistSettings: View {
    let theme: Theme
    @State private var hosts: [String] = ShieldsSettings.popupAllowlist()
    @State private var draft = ""
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Link & popup allowlist")
                .font(StockAppearance.font(size: 12, weight: .semibold))
                .foregroundStyle(Color(theme.fg))
            Text("Built-in allowed: " + BrowserShield.defaultAllowedPopupHosts.joined(separator: ", ") + " · Local, tailnet and sign-in hosts are always allowed.")
                .font(StockAppearance.font(size: 10))
                .foregroundStyle(Color(theme.fgMuted))
            HStack(spacing: 6) {
                TextField("example.com", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .hardwareKeyboardQuiet()
                    .accessibilityIdentifier("settings-popup-allowlist-input")
                Button("Add") { addDraft() }
                    .frame(minHeight: 24)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("settings-popup-allowlist-add")
            }
            if !error.isEmpty {
                Text(error)
                    .font(StockAppearance.font(size: 10))
                    .foregroundStyle(Color(theme.err))
            }
            if hosts.isEmpty {
                Text("No custom allowed domains yet. Add a domain here or via opad-ctl settings popupAllowlist=...")
                    .font(StockAppearance.font(size: 10))
                    .foregroundStyle(Color(theme.fgMuted))
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(hosts, id: \.self) { host in
                        HStack {
                            Text(host)
                                .font(StockAppearance.font(size: 11))
                                .foregroundStyle(Color(theme.fg))
                            Spacer()
                            Button("Remove") {
                                hosts = ShieldsSettings.removePopupAllowedHost(host)
                            }
                            .font(StockAppearance.font(size: 11))
                            .accessibilityIdentifier("settings-popup-allowlist-remove-\(host)")
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ShieldsSettings.popupAllowlistDidChange)) { _ in
            hosts = ShieldsSettings.popupAllowlist()
        }
    }

    private func addDraft() {
        if let updated = ShieldsSettings.addPopupAllowedHost(draft) {
            hosts = updated
            draft = ""
            error = ""
        } else {
            error = "Enter a valid domain name (e.g. instagram.com)"
        }
    }
}

/// Settings › Browser: filter-list status, a manual update, and where each list comes from.
struct FilterListSettings: View {
    @ObservedObject var updater = FilterListUpdater.shared
    let theme: Theme
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsActionRow {
                Text(updater.busy ? updater.status : summary).foregroundStyle(Color(theme.fgMuted))
            } action: {
                Button { Task { await updater.update() } } label: { Text("Update Filter Lists") }
                    .frame(minHeight: 24).disabled(updater.busy)
                    .accessibilityIdentifier("settings-update-filter-lists")
            }
            Text("Lists are downloaded from their publishers and compiled on this iPad; none ship with OPad. "
                 + FilterListCatalog.sources.map { "\($0.name) (\($0.license))" }.joined(separator: " · "))
                .font(StockAppearance.font(size: 10))
                .foregroundStyle(Color(theme.fgMuted))
        }
    }
    private var summary: String {
        guard let meta = updater.meta else { return updater.status.isEmpty ? "Filter lists not downloaded yet" : updater.status }
        return "\(meta.rules.formatted()) filter rules (\(updater.cachedCount)/\(updater.totalLists) lists) · updated \(meta.updated.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// R24b n-N8: a status with an action button. Side by side while both fit; in a narrow Settings window the button drops
/// to its own line under the status and wraps there, so "Update Filter Lists" and "Reset site mic/camera permissions"
/// never truncate.
struct SettingsActionRow<Status: View, Action: View>: View {
    @ViewBuilder var status: Status
    @ViewBuilder var action: Action
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                status
                Spacer()
                action.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                status.fixedSize(horizontal: false, vertical: true)
                action.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
