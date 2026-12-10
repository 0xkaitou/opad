import Foundation

/// Technical facts only (never clipboard or file contents) about OPad's own listeners and sync services, kept in
/// Documents as the last ~200 lines.
enum ServiceLog {
    static let fileName = "services.log"

    static func write(_ line: String) {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let file = dir.appendingPathComponent(fileName)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let lines = (old.split(separator: "\n").suffix(200).map(String.init) + ["\(stamp) \(line)"]).joined(separator: "\n")
        try? lines.write(to: file, atomically: true, encoding: .utf8)
    }
}
