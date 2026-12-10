import Foundation
import Network

/// A LAN SSH server discovered via Bonjour/mDNS (`_ssh._tcp`).
struct DiscoveredSSHHost: Identifiable, Equatable, Hashable {
    let id: String
    let serviceName: String
    let alias: String
    let hostname: String
    let port: Int

    static func make(serviceName: String, domain: String, port: Int = 22) -> DiscoveredSSHHost {
        let trimmedName = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmedName.isEmpty ? "ssh-host" : trimmedName
        let cleanDomain = domain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let effectiveDomain = cleanDomain.isEmpty ? "local" : cleanDomain
        let hostSlug = slugify(safeName)
        let hostname: String
        if safeName.lowercased().hasSuffix("." + effectiveDomain.lowercased()) {
            hostname = safeName
        } else {
            hostname = "\(hostSlug).\(effectiveDomain)"
        }
        let validPort = (1...65535).contains(port) ? port : 22
        return DiscoveredSSHHost(
            id: "\(safeName).\(effectiveDomain)",
            serviceName: safeName,
            alias: hostSlug,
            hostname: hostname,
            port: validPort
        )
    }

    private static func slugify(_ raw: String) -> String {
        let lowered = raw.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        var out = ""
        var previousDash = false
        for scalar in lowered.unicodeScalars {
            if allowed.contains(scalar) {
                let isDash = scalar == "-"
                if isDash && (out.isEmpty || previousDash) { continue }
                out.unicodeScalars.append(scalar)
                previousDash = isDash
            } else if !out.isEmpty && !previousDash {
                out.append("-")
                previousDash = true
            }
        }
        while out.last == "-" { out.removeLast() }
        return out.isEmpty ? "ssh-host" : out
    }
}

/// Formats the 1-line remote shell command to install an Ed25519 public key into `~/.ssh/authorized_keys`.
enum SSHKeyInstallCommand {
    static func format(publicKey: String) -> String {
        let sanitized = publicKey
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "'", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '\(sanitized)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    }
}

/// Browses the local network for `_ssh._tcp` Bonjour services without crashing offline or on Simulator.
@MainActor final class BonjourSSHDiscovery: ObservableObject {
    @Published private(set) var hosts: [DiscoveredSSHHost] = []
    @Published private(set) var isBrowsing = false

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "org.omarchypad.bonjour-ssh")

    /// Reads `discovery.bonjour` from the config in Documents (default on).
    static var enabled: () -> Bool = {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return true }
        return Config.loadResilient(at: documents).config.discovery?.bonjour ?? true
    }

    func start() {
        guard browser == nil, Self.enabled() else { return }
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_ssh._tcp", domain: nil)
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: descriptor, using: parameters)
        self.browser = browser
        isBrowsing = true

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.browser === browser else { return }
                switch state {
                case .ready:
                    self.isBrowsing = true
                case .failed, .cancelled:
                    self.isBrowsing = false
                default:
                    break
                }
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = Self.extractHosts(from: results)
            Task { @MainActor [weak self] in
                guard let self, self.browser === browser else { return }
                self.hosts = parsed
            }
        }

        browser.start(queue: queue)
    }

    func stop() {
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
        isBrowsing = false
    }

    deinit {
        browser?.cancel()
    }

    nonisolated static func extractHosts(from results: Set<NWBrowser.Result>) -> [DiscoveredSSHHost] {
        var unique: [String: DiscoveredSSHHost] = [:]
        for result in results {
            guard case let .service(name, _, domain, _) = result.endpoint else { continue }
            let host = DiscoveredSSHHost.make(serviceName: name, domain: domain, port: 22)
            unique[host.id] = host
        }
        return unique.values.sorted {
            $0.alias.localizedStandardCompare($1.alias) == .orderedAscending
        }
    }
}
