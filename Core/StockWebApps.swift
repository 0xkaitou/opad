import Foundation

/// Loads the 19 stock upstream Omarchy web apps from bundled JSON data (Section 13.3).
enum StockWebApps {
    private static let resourceName = "stock-web-apps"
    private static let resourceSubdirectory = "Catalog"

    /// Bundled stock web apps, loaded from `Resources/Catalog/stock-web-apps.json`.
    static let bundled: [WebPreset] = loadBundled(from: Bundle.main)

    static func loadBundled(from bundle: Bundle) -> [WebPreset] {
        let candidates: [URL?] = [
            bundle.url(forResource: resourceName, withExtension: "json", subdirectory: resourceSubdirectory),
            bundle.url(forResource: resourceName, withExtension: "json"),
            bundle.bundleURL.appendingPathComponent(resourceSubdirectory).appendingPathComponent(resourceName + ".json")
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([WebPreset].self, from: data),
               !decoded.isEmpty {
                return decoded.filter { isHTTPS($0.url) }
            }
        }
        // Fallback for unit-test bundles where resources are attached to another bundle.
        for candidate in Bundle.allBundles {
            if let url = candidate.url(forResource: resourceName, withExtension: "json", subdirectory: resourceSubdirectory)
                ?? candidate.url(forResource: resourceName, withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([WebPreset].self, from: data),
               !decoded.isEmpty {
                return decoded.filter { isHTTPS($0.url) }
            }
        }
        return []
    }

    static func isHTTPS(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// Merges user `webApps` over stock entries by name (case-insensitive) and filters out removed names.
    static func merged(
        stock: [WebPreset] = bundled,
        userApps: [WebPreset]?,
        removed: [String]? = nil
    ) -> [WebPreset] {
        let removedKeys = Set((removed ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let users = (userApps ?? []).filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        var userByKey: [String: WebPreset] = [:]
        var userOrder: [String] = []
        for app in users {
            let key = app.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if userByKey[key] == nil { userOrder.append(key) }
            userByKey[key] = app
        }

        var result: [WebPreset] = []
        var usedUserKeys = Set<String>()

        for app in stock {
            let key = app.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let override = userByKey[key] {
                if !removedKeys.contains(key) { result.append(override) }
                usedUserKeys.insert(key)
            } else if !removedKeys.contains(key) {
                result.append(app)
            }
        }

        for key in userOrder where !usedUserKeys.contains(key) && !removedKeys.contains(key) {
            if let app = userByKey[key] {
                result.append(app)
            }
        }

        return result
    }
}
