import Foundation

/// Text OPad puts on the pasteboard only to paste it at once (dictation with no text input to type into). Those
/// writes are this device's alone (local-only, gone after `lifetime`), and what
/// was on the pasteboard before comes back after `restoreDelay` unless something else copied in between.
enum TransientClipboard {
    static let lifetime: TimeInterval = 5
    static let restoreDelay: TimeInterval = 1
}

/// The pasteboard change counts OPad made itself for a transient paste (and its restore), so
/// nothing that watches the pasteboard treats them as a copy.
struct TransientChangeLedger: Equatable, Sendable {
    private(set) var counts: [Int] = []
    static let limit = 16
    mutating func mark(_ changeCount: Int) {
        counts.removeAll { $0 == changeCount }
        counts.append(changeCount)
        if counts.count > Self.limit { counts.removeFirst(counts.count - Self.limit) }
    }
    func contains(_ changeCount: Int) -> Bool { counts.contains(changeCount) }
}
