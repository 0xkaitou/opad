import Foundation

/// Bounded, privacy-safe ring buffer of dictation pipeline events. Holds technical facts only
/// (timestamps, trigger source, permission and recognizer capability, audio format, error codes,
/// state transitions). It never records transcript text or any user data.
struct DictationDiagnosticsRing: Equatable {
    static let defaultCapacity = 400
    private(set) var lines: [String] = []
    let capacity: Int

    init(capacity: Int = DictationDiagnosticsRing.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    mutating func append(_ event: String, at date: Date = Date()) {
        let stamp = Self.formatter.string(from: date)
        let clean = event.replacingOccurrences(of: "\n", with: " ")
        lines.append("\(stamp) \(clean)")
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
    }

    var text: String { lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n") }

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

/// Process-wide logger writing the ring to `Documents/dictation-debug.log` so a failure on real
/// hardware can be pulled wirelessly with `devicectl device copy from`. Personal builds always keep it;
/// other builds keep nothing unless `dictation.verbose` is on.
final class DictationDiagnostics: @unchecked Sendable {
    static let shared = DictationDiagnostics(enabled: DictationDiagnostics.keepsLog)
    static let keepsLog = verbose
    private let queue = DispatchQueue(label: "opad.dictation-diagnostics")
    private var ring: DictationDiagnosticsRing
    private let url: URL?
    private let enabled: Bool

    init(enabled: Bool = true, url: URL? = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("dictation-debug.log"),
         capacity: Int = DictationDiagnosticsRing.defaultCapacity) {
        self.enabled = enabled
        self.url = enabled ? url : nil
        var initial = DictationDiagnosticsRing(capacity: capacity)
        if let url, let existing = try? String(contentsOf: url, encoding: .utf8) {
            for line in existing.split(separator: "\n").suffix(capacity) { initial.appendRaw(String(line)) }
        }
        ring = initial
    }

    /// Per-key chatter (modifier presses) is opt-in: `defaults write … dictation.verbose -bool YES`.
    static let verbose: Bool = UserDefaults.standard.bool(forKey: "dictation.verbose")
    private var writePending = false

    func log(_ event: String) {
        guard enabled else { return }
        queue.async { [self] in
            ring.append(event)
            // Coalesce disk writes: at most one atomic rewrite per second, never per event.
            guard !writePending, url != nil else { return }
            writePending = true
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                writePending = false
                if let url { try? ring.text.write(to: url, atomically: true, encoding: .utf8) }
            }
        }
    }

    /// Test hook: waits for pending writes.
    func flush() { queue.sync { if let url { try? ring.text.write(to: url, atomically: true, encoding: .utf8) } } }
    var snapshot: String { queue.sync { ring.text } }
}

extension DictationDiagnosticsRing {
    fileprivate mutating func appendRaw(_ line: String) {
        lines.append(line)
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
    }
}
