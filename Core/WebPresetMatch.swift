import Foundation

/// Matches a tile address to a configured web app. Exact URL wins; otherwise the
/// origin (scheme-agnostic host AND port) must agree, so two apps served from the
/// same host on different ports never share a preset or its website data store.
enum WebPresetMatch {
    static func origin(_ string: String) -> String? {
        guard let url = URL(string: string), let host = url.host?.lowercased() else { return nil }
        let scheme = url.scheme?.lowercased() ?? "https"
        let port = url.port ?? (scheme == "http" ? 80 : 443)
        return "\(host):\(port)"
    }

    static func preset(for address: String, in apps: [WebPreset]) -> WebPreset? {
        guard let target = origin(address) else { return nil }
        return apps.first(where: { $0.url == address }) ?? apps.first { origin($0.url) == target }
    }
}
