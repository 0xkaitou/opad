import UIKit
import UniformTypeIdentifiers

/// The one pasteboard the app reads and writes. Production: the system general pasteboard. Under XCTest (or when a test injects
/// one) an isolated, uniquely named pasteboard, so no test can ever reach `UIPasteboard.general` — the Simulator syncs that to the
/// host Mac, where clipboard bridges would broadcast a test's text to real devices.
enum AppPasteboard {
    private static let isolated = UIPasteboard(name: UIPasteboard.Name("org.omarchypad.test.\(UUID().uuidString)"), create: true)!
    nonisolated(unsafe) static var override: UIPasteboard?
    static var runningTests: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil }
    static var board: UIPasteboard { override ?? (runningTests ? isolated : .general) }

    /// Change counts of OPad's own transient writes (see `TransientClipboard`); Clipboard Sync never pushes these.
    @MainActor static var transient = TransientChangeLedger()

    /// Put `text` on the pasteboard just long enough to paste it: local-only (no Universal Clipboard to other devices),
    /// expiring after `TransientClipboard.lifetime`, skipped by Clipboard Sync, and the earlier contents put back
    /// (local-only too) after `TransientClipboard.restoreDelay` unless something else was copied meanwhile.
    @MainActor static func transientPaste(_ text: String, restoreAfter delay: TimeInterval = TransientClipboard.restoreDelay,
                                          paste: () -> Void) {
        let pasteboard = board
        let prior = pasteboard.items
        pasteboard.setItems([[UTType.utf8PlainText.identifier: text]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(TransientClipboard.lifetime)])
        let ours = pasteboard.changeCount
        transient.mark(ours)
        paste()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard pasteboard.changeCount == ours else { return }
            pasteboard.setItems(prior, options: [.localOnly: true])
            transient.mark(pasteboard.changeCount)
        }
    }

    /// Text left on the pasteboard for the user to paste by hand (dictation that found nowhere to go): local-only and
    /// skipped by Clipboard Sync, but kept until they paste it.
    @MainActor static func keepLocal(_ text: String) {
        board.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
        transient.mark(board.changeCount)
    }
}
