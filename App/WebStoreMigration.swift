import WebKit

/// One-time, non-destructive copy of the old per-web-app cookie stores into the shared default store, so moving
/// every Web tile onto one store keeps the user signed in. The legacy stores are left on disk untouched. Web tiles
/// wait for it (at most `timeout`) before their first load.
@MainActor final class WebStoreMigration {
    static let shared = WebStoreMigration()

    static let timeout: TimeInterval = 5

    var defaults: UserDefaults = .standard
    private(set) var running = false
    private var waiting: [() -> Void] = []

    /// Runs the migration once per install. Nothing to do (no web apps configured, flag already set) returns at once.
    func start(webAppURLs: [String]) {
        guard !running, !defaults.bool(forKey: WebDataStorePolicy.migrationKey) else { return }
        let stores = WebDataStorePolicy.legacyStores(webAppURLs: webAppURLs)
        guard !stores.isEmpty else { return }
        running = true
        let generation = UUID()
        current = generation
        Task { @MainActor in
            let copied = await Self.migrate(stores, available: Set(await WKWebsiteDataStore.allDataStoreIdentifiers),
                                            into: .default())
            NSLog("OPad web store: copied \(copied) legacy cookie(s) into the shared store")
            self.defaults.set(true, forKey: WebDataStorePolicy.migrationKey)
            if self.current == generation { self.finish() }
        }
        // WebKit should answer in milliseconds; never hold the tiles hostage if it does not.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout) { [weak self] in
            if self?.current == generation { self?.finish() }
        }
    }
    private var current: UUID?

    /// Runs `body` now, or once the migration in flight has finished.
    func whenReady(_ body: @escaping () -> Void) {
        if running { waiting.append(body) } else { body() }
    }

    private func finish() {
        running = false
        current = nil
        let ready = waiting
        waiting = []
        ready.forEach { $0() }
    }

    /// Copies the unexpired cookies of each legacy store that exists into `target`, never replacing one `target`
    /// already has. Returns how many were copied.
    static func migrate(_ identifiers: [UUID], available: Set<UUID>, into target: WKWebsiteDataStore) async -> Int {
        var legacy: [HTTPCookie] = []
        for id in identifiers where available.contains(id) {
            legacy += await WKWebsiteDataStore(forIdentifier: id).httpCookieStore.allCookies()
        }
        guard !legacy.isEmpty else { return 0 }
        let existing = await target.httpCookieStore.allCookies()
        let copy = WebDataStorePolicy.cookiesToCopy(legacy: legacy, existing: existing)
        for cookie in copy { await target.httpCookieStore.setCookie(cookie) }
        return copy.count
    }
}
