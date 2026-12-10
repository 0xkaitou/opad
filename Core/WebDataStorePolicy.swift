import CryptoKit
import Foundation

/// Where a Web tile keeps cookies and site data. Every Web tile, browser or web app, shares the persistent default
/// store, so signing in once (Google, GitHub, a company SSO) signs in every tile, like one Safari profile, and
/// survives relaunches. Only an ephemeral tile gets a throwaway store.
///
/// Before this, a pinned web app kept its own store, named by a hash of its URL; `legacyIdentifier` reproduces that
/// name so a one-time migration can copy those cookies into the shared store.
enum WebDataStorePolicy {
    enum Store: Equatable, Sendable { case shared, ephemeral }

    static func store(ephemeral: Bool) -> Store { ephemeral ? .ephemeral : .shared }
    /// A Private browser tile gets its own throwaway store; every other Web tile shares the default one.
    static func store(for tile: Tile) -> Store { store(ephemeral: tile.isIncognito) }

    /// The identifier the old per-app store used: the first 16 bytes of SHA-256 of the preset URL.
    static func legacyIdentifier(for url: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(url.utf8)).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    /// UserDefaults flag: the legacy cookies were copied once. Bump the suffix only to run it again on purpose.
    static let migrationKey = "opad.webStore.legacyCookiesMigrated.v1"

    /// The distinct legacy stores to read, one per configured web app URL, in config order.
    static func legacyStores(webAppURLs: [String]) -> [UUID] {
        var seen = Set<UUID>()
        return webAppURLs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map(legacyIdentifier(for:))
            .filter { seen.insert($0).inserted }
    }

    /// A cookie's identity in a store: setting a cookie with the same name, domain and path replaces it.
    struct CookieKey: Hashable, Sendable {
        var name: String
        var domain: String
        var path: String

        init(name: String, domain: String, path: String) {
            self.name = name
            self.domain = domain.lowercased()
            self.path = path.isEmpty ? "/" : path
        }

        init(_ cookie: HTTPCookie) { self.init(name: cookie.name, domain: cookie.domain, path: cookie.path) }
    }

    /// The legacy cookies to copy: unexpired ones the shared store does not already have. Never overwrites, so a
    /// newer sign-in in the shared store wins; among legacy duplicates the first store listed wins.
    static func cookiesToCopy(legacy: [HTTPCookie], existing: [HTTPCookie], now: Date = Date()) -> [HTTPCookie] {
        var taken = Set(existing.map(CookieKey.init))
        return legacy.filter { cookie in
            if let expiry = cookie.expiresDate, expiry <= now { return false }
            return taken.insert(CookieKey(cookie)).inserted
        }
    }
}
