import XCTest

/// Saved Networks quick-switcher: metadata in UserDefaults, passphrases only in the secret store (the Keychain in the app).
final class SavedWiFiTests: XCTestCase {
    private final class MemorySecrets: WiFiSecretStore {
        var items: [String: String] = [:]
        func passphrase(for ssid: String) -> String? { items[ssid] }
        func save(_ passphrase: String, for ssid: String) throws { items[ssid] = passphrase }
        func remove(for ssid: String) { items[ssid] = nil }
    }
    private struct FailingSecrets: WiFiSecretStore {
        func passphrase(for ssid: String) -> String? { nil }
        func save(_ passphrase: String, for ssid: String) throws { throw NSError(domain: "keychain", code: -25300) }
        func remove(for ssid: String) {}
    }

    func testRememberPutsNewestFirstAndDedupes() throws {
        let secrets = MemorySecrets()
        var store = SavedWiFiStore()
        try store.remember("Home", passphrase: "hunter22", secrets: secrets)
        try store.remember("Cafe", passphrase: "", secrets: secrets)
        try store.remember("Home", passphrase: "hunter22", secrets: secrets)
        XCTAssertEqual(store.ssids, ["Home", "Cafe"], "an existing network moves up, never doubles")
        XCTAssertEqual(store.networks.map(\.hasPassphrase), [true, false])
        XCTAssertEqual(secrets.items, ["Home": "hunter22"], "an open network keeps no passphrase")
    }

    func testNamesAreTrimmedAndInvalidOnesRefused() throws {
        let secrets = MemorySecrets()
        var store = SavedWiFiStore()
        XCTAssertTrue(try store.remember("  Office ", passphrase: nil, secrets: secrets))
        XCTAssertFalse(try store.remember("   ", passphrase: "x", secrets: secrets))
        XCTAssertFalse(try store.remember(String(repeating: "a", count: 33), passphrase: nil, secrets: secrets), "SSIDs are at most 32 bytes")
        XCTAssertEqual(store.ssids, ["Office"])
        XCTAssertTrue(secrets.items.isEmpty)
    }

    func testReopeningAnOpenNetworkClearsAStalePassphrase() throws {
        let secrets = MemorySecrets()
        var store = SavedWiFiStore()
        try store.remember("Lab", passphrase: "old-secret", secrets: secrets)
        try store.remember("Lab", passphrase: "", secrets: secrets)
        XCTAssertNil(secrets.items["Lab"])
        XCTAssertEqual(store.networks, [SavedWiFiNetwork(ssid: "Lab", hasPassphrase: false)])
    }

    func testAKeychainFailureLeavesTheListUnchanged() {
        var store = SavedWiFiStore()
        XCTAssertThrowsError(try store.remember("Home", passphrase: "pw", secrets: FailingSecrets()))
        XCTAssertTrue(store.ssids.isEmpty)
    }

    func testReorderForgetAndActiveMatch() throws {
        let secrets = MemorySecrets()
        var store = SavedWiFiStore()
        for name in ["C", "B", "A"] { try store.remember(name, passphrase: "pw-" + name, secrets: secrets) }
        XCTAssertEqual(store.ssids, ["A", "B", "C"])
        store.move("C", to: 0)
        XCTAssertEqual(store.ssids, ["C", "A", "B"])
        store.move("C", to: 99)
        XCTAssertEqual(store.ssids, ["A", "B", "C"])
        XCTAssertTrue(store.forget("B", secrets: secrets))
        XCTAssertEqual(store.ssids, ["A", "C"])
        XCTAssertNil(secrets.items["B"], "forgetting removes the Keychain passphrase too")
        XCTAssertFalse(store.forget("B", secrets: secrets))
        XCTAssertTrue(store.isActive("A", current: "A"))
        XCTAssertFalse(store.isActive("A", current: "a"), "SSIDs are case-sensitive")
        XCTAssertFalse(store.isActive("A", current: nil))
    }

    func testNetworksIPadOSAlreadyHoldsJoinTheEnd() throws {
        var store = SavedWiFiStore()
        try store.remember("Home", passphrase: nil, secrets: MemorySecrets())
        store.adopt(configured: ["Work", "Home", "Annex"])
        XCTAssertEqual(store.ssids, ["Home", "Annex", "Work"])
    }

    func testPersistedMetadataHoldsNoSecrets() throws {
        let secrets = MemorySecrets()
        var store = SavedWiFiStore()
        try store.remember("Home", passphrase: "correct horse battery", secrets: secrets)
        try store.remember("Cafe", passphrase: "espresso-2fa", secrets: secrets)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "saved-wifi-\(UUID().uuidString)"))
        store.save(defaults)
        let raw = try XCTUnwrap(defaults.data(forKey: SavedWiFiStore.defaultsKey))
        let text = try XCTUnwrap(String(data: raw, encoding: .utf8))
        XCTAssertFalse(text.contains("correct horse") || text.contains("espresso"), text)
        let objects = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [[String: Any]])
        XCTAssertEqual(Set(objects.flatMap(\.keys)), ["ssid", "hasPassphrase"])
        XCTAssertEqual(SavedWiFiStore.load(defaults), store, "round trip")
        XCTAssertEqual(SavedWiFiStore.decoded(Data("not json".utf8)).ssids, [])
    }

    func testNameNoteIsHonestAboutLocation() {
        XCTAssertNil(WiFiNameAccess.allowed.note(ssid: "Home", connected: true))
        XCTAssertNotNil(WiFiNameAccess.allowed.note(ssid: nil, connected: true))
        XCTAssertNil(WiFiNameAccess.allowed.note(ssid: nil, connected: false))
        XCTAssertEqual(WiFiNameAccess.notDetermined.note(ssid: nil, connected: true), "Allow Location to show the network name")
        XCTAssertTrue(WiFiNameAccess.denied.note(ssid: nil, connected: true)!.contains("Location is off"))
        XCTAssertTrue(WiFiNameAccess.notDetermined.canAsk)
        XCTAssertFalse(WiFiNameAccess.denied.canAsk, "after a no, the panel never asks again")
    }

    func testRowsEndWithOpenSettingsInEveryBuild() {
        XCTAssertEqual(NetworkPanelModel.rowIDs(managed: false, saved: ["Home"], hasIP: true), ["wifi", "qr", "speed", "copy-ip", "settings"])
        XCTAssertEqual(NetworkPanelModel.rowIDs(managed: true, saved: ["Home", "Cafe"], hasIP: false),
                       ["wifi", "qr", "speed", "saved-Home", "saved-Cafe", "settings"])
        XCTAssertEqual(NetworkPanelModel.settingsHint, "New nearby network? Swipe down top-right for Control Center Wi-Fi.")
    }
}

/// The Network panel's Location button never does nothing: it asks once while iPadOS can show a prompt, otherwise Settings.
final class WiFiNameAllowStepTests: XCTestCase {
    func testFirstTapAsksLaterTapsGoToSettings() {
        XCTAssertEqual(WiFiNameAllowStep.onTap(.notDetermined, askedThisLaunch: false), .ask)
        XCTAssertEqual(WiFiNameAllowStep.onTap(.notDetermined, askedThisLaunch: true), .openSettings,
                       "iPadOS ignores a second request in the same launch, silently")
        for access in [WiFiNameAccess.denied, .restricted, .servicesOff] {
            XCTAssertEqual(WiFiNameAllowStep.onTap(access, askedThisLaunch: false), .openSettings)
            XCTAssertEqual(access.buttonTitle, "Open Settings")
        }
        XCTAssertEqual(WiFiNameAccess.notDetermined.buttonTitle, "Allow")
        XCTAssertNil(WiFiNameAccess.allowed.buttonTitle)
    }

    func testNoPromptAfterAskingFallsBackToSettings() {
        XCTAssertEqual(WiFiNameAllowStep.afterAsk(promptShown: false, access: .notDetermined), .openSettings)
        XCTAssertNil(WiFiNameAllowStep.afterAsk(promptShown: true, access: .notDetermined), "the prompt is up: wait for the answer")
        XCTAssertNil(WiFiNameAllowStep.afterAsk(promptShown: false, access: .allowed))
        XCTAssertNotNil(WiFiNameAccess.servicesOff.note(ssid: nil, connected: true))
    }
}
