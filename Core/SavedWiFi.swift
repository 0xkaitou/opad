import Foundation

/// Where a saved network's passphrase lives. The app's store is the iOS Keychain; nothing else may hold one.
protocol WiFiSecretStore {
    func passphrase(for ssid: String) -> String?
    func save(_ passphrase: String, for ssid: String) throws
    func remove(for ssid: String)
}

/// One saved network as the Network panel lists it. Metadata only: the passphrase is never part of it.
struct SavedWiFiNetwork: Codable, Equatable, Identifiable {
    var ssid: String
    /// A passphrase for it sits in the Keychain.
    var hasPassphrase: Bool
    var id: String { ssid }
}

/// The Saved Networks quick-switcher: names and order, kept in UserDefaults; passphrases go to a `WiFiSecretStore`.
struct SavedWiFiStore: Equatable {
    static let defaultsKey = "opad.wifi.saved"
    /// The Keychain account for a network's passphrase.
    static func keychainAccount(_ ssid: String) -> String { "wifi/" + ssid }
    /// SSIDs are 1...32 bytes; surrounding blanks are almost always a typo.
    static func normalized(_ ssid: String) -> String? {
        let name = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 32 else { return nil }
        return name
    }

    private(set) var networks: [SavedWiFiNetwork] = []

    init(networks: [SavedWiFiNetwork] = []) {
        self.networks = []
        for n in networks where Self.normalized(n.ssid) == n.ssid && !self.networks.contains(where: { $0.ssid == n.ssid }) {
            self.networks.append(n)
        }
    }

    var ssids: [String] { networks.map(\.ssid) }
    func contains(_ ssid: String) -> Bool { networks.contains { $0.ssid == ssid } }
    func isActive(_ ssid: String, current: String?) -> Bool { current != nil && ssid == current }

    /// Remember a network that was just joined: newest first, an existing entry moves up instead of doubling. A non-empty
    /// passphrase goes to `secrets`; an empty one (an open network) clears any stale one.
    @discardableResult
    mutating func remember(_ ssid: String, passphrase: String?, secrets: WiFiSecretStore) throws -> Bool {
        guard let name = Self.normalized(ssid) else { return false }
        var hasPassphrase = false
        if let passphrase, !passphrase.isEmpty {
            try secrets.save(passphrase, for: name)
            hasPassphrase = true
        } else {
            secrets.remove(for: name)
        }
        networks.removeAll { $0.ssid == name }
        networks.insert(SavedWiFiNetwork(ssid: name, hasPassphrase: hasPassphrase), at: 0)
        return true
    }

    /// Networks iPadOS already holds for this app but we never listed (joined before this store existed) join the end.
    mutating func adopt(configured: [String]) {
        for ssid in configured.sorted() where Self.normalized(ssid) == ssid && !contains(ssid) {
            networks.append(SavedWiFiNetwork(ssid: ssid, hasPassphrase: false))
        }
    }

    mutating func move(_ ssid: String, to index: Int) {
        guard let from = networks.firstIndex(where: { $0.ssid == ssid }) else { return }
        let item = networks.remove(at: from)
        networks.insert(item, at: max(0, min(index, networks.count)))
    }

    /// Forget a network: its entry and its Keychain passphrase.
    @discardableResult
    mutating func forget(_ ssid: String, secrets: WiFiSecretStore) -> Bool {
        secrets.remove(for: ssid)
        let before = networks.count
        networks.removeAll { $0.ssid == ssid }
        return networks.count != before
    }

    // MARK: Persistence (metadata only)

    func encoded() -> Data { (try? JSONEncoder().encode(networks)) ?? Data("[]".utf8) }
    static func decoded(_ data: Data?) -> SavedWiFiStore {
        guard let data, let list = try? JSONDecoder().decode([SavedWiFiNetwork].self, from: data) else { return SavedWiFiStore() }
        return SavedWiFiStore(networks: list)
    }
    static func load(_ defaults: UserDefaults) -> SavedWiFiStore { decoded(defaults.data(forKey: defaultsKey)) }
    func save(_ defaults: UserDefaults) { defaults.set(encoded(), forKey: Self.defaultsKey) }
}

/// What the Network panel can say about the current network's name, which iPadOS only hands over with Location allowed.
enum WiFiNameAccess: Equatable {
    case allowed, notDetermined, denied, restricted
    /// Location Services are off for the whole iPad: no app can ask until they are back on.
    case servicesOff

    /// A line under the panel header, or nil when the name shows (or nothing honest needs saying).
    func note(ssid: String?, connected: Bool) -> String? {
        switch self {
        case .allowed: return ssid == nil && connected ? "iPadOS did not report the network name" : nil
        case .notDetermined: return "Allow Location to show the network name"
        case .denied: return "Location is off for OPad, so iPadOS hides the network name"
        case .restricted: return "Location is restricted on this iPad, so the network name is hidden"
        case .servicesOff: return "Location Services are off on this iPad, so the network name is hidden"
        }
    }
    var canAsk: Bool { self == .notDetermined }
    /// The note's button: ask while iPadOS still can, otherwise the way to Settings; none once allowed.
    var buttonTitle: String? {
        switch self {
        case .allowed: nil
        case .notDetermined: "Allow"
        case .denied, .restricted, .servicesOff: "Open Settings"
        }
    }
}

/// What tapping the note's button does. iPadOS shows the Location prompt at most once per launch while undecided and
/// ignores `requestWhenInUseAuthorization` otherwise, silently; so every tap either asks or ends in Settings.
enum WiFiNameAllowStep: Equatable {
    case ask, openSettings

    static func onTap(_ access: WiFiNameAccess, askedThisLaunch: Bool) -> WiFiNameAllowStep {
        access == .notDetermined && !askedThisLaunch ? .ask : .openSettings
    }
    /// How long a prompt has to appear (the app resigns active under it) before the tap falls back to Settings.
    static let promptWait: TimeInterval = 1.5
    /// After asking: nil when iPadOS answered or showed its prompt, else Settings.
    static func afterAsk(promptShown: Bool, access: WiFiNameAccess) -> WiFiNameAllowStep? {
        promptShown || access != .notDetermined ? nil : .openSettings
    }
}

extension NetworkPanelModel {
    static let openSettingsTitle = "Open iPad Settings"
    static let settingsHint = "New nearby network? Swipe down top-right for Control Center Wi-Fi."
    static let savedHeader = "SAVED NETWORKS"
    static let joinHeader = "JOIN OTHER NETWORK"

    /// Keyboard rows in panel order: the header switch and actions, the saved networks (managed builds), the IP copy, and
    /// Open iPad Settings, which every build has.
    static func rowIDs(managed: Bool, saved: [String], hasIP: Bool) -> [String] {
        ["wifi", "qr", "speed"] + (hasIP ? ["copy-ip"] : []) + (managed ? saved.map { "saved-" + $0 } : []) + ["settings"]
    }
}
