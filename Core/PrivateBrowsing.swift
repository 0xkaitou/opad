import Foundation

/// The Private (incognito) browser: a Web tile on a non-persistent website data store whose pages are never written
/// back to the desk, so nothing of it survives the tile: no cookies, no site data, no address in the saved layout.
enum PrivateBrowsing {
    static let action = "browser-private"
    static let badge = "Private"

    /// A new Private browser tile (no address: it opens on the address bar).
    static func tile(address: String? = nil) -> Tile {
        var tile = Tile(kind: .web, address: address)
        tile.incognito = true
        return tile
    }

    /// Whether a page the tile reached may be written back to the desk (and so to disk).
    static func recordsAddress(_ tile: Tile) -> Bool { !tile.isIncognito }

    /// Whether the tile wears the Private badge in its address bar and titlebar.
    static func showsBadge(_ tile: Tile) -> Bool { tile.kind == .web && tile.isIncognito }
}
