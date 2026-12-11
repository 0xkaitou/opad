import Foundation

/// Technical facts only (never clipboard or file contents) about OPad's own listeners and sync services, kept in
/// Documents as the last ~200 lines. All disk reads/writes run off `@MainActor` on a dedicated `.utility` serial queue.
enum ServiceLog {
    static let fileName = "services.log"

    private static let maxLines = 200
    private static let flushDelay: TimeInterval = 0.25
    private static let queue = DispatchQueue(label: "org.omarchypad.servicelog", qos: .utility)

    private final class State: @unchecked Sendable {
        let formatter = ISO8601DateFormatter()
        var loadedFile: URL?
        var ring: [String] = []
        var pendingFlush: DispatchWorkItem?
        var dirty = false
    }

    private static let state = State()

    static func write(_ line: String) {
        let now = Date()
        queue.async {
            guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let file = dir.appendingPathComponent(fileName)
            if state.loadedFile != file {
                let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                state.ring = existing.split(separator: "\n").suffix(maxLines).map(String.init)
                state.loadedFile = file
            }
            let stamp = state.formatter.string(from: now)
            state.ring.append("\(stamp) \(line)")
            if state.ring.count > maxLines {
                state.ring.removeFirst(state.ring.count - maxLines)
            }
            state.dirty = true
            state.pendingFlush?.cancel()
            let work = DispatchWorkItem {
                flushLocked(to: file)
            }
            state.pendingFlush = work
            queue.asyncAfter(deadline: .now() + flushDelay, execute: work)
        }
    }

    /// Flushes any buffered log entries immediately (safe for shutdown or tests).
    static func flush(sync: Bool = false) {
        let work = {
            state.pendingFlush?.cancel()
            state.pendingFlush = nil
            guard let file = state.loadedFile else { return }
            flushLocked(to: file)
        }
        if sync {
            queue.sync(execute: work)
        } else {
            queue.async(execute: work)
        }
    }

    private static func flushLocked(to file: URL) {
        guard state.dirty else { return }
        state.dirty = false
        state.pendingFlush = nil
        let body = state.ring.joined(separator: "\n")
        try? body.write(to: file, atomically: true, encoding: .utf8)
    }
}
