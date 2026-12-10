import Foundation

enum ClipboardSource: String, Codable, Equatable {
    case osc52
    case localCopy
    case pasteboardRead
}

struct ClipboardEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var source: ClipboardSource
    var createdAt: Date

    var preview: String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if collapsed.count <= 96 { return collapsed }
        return String(collapsed.prefix(95)) + "…"
    }
}

struct ClipboardHistory: Codable, Equatable {
    static let maxItems = 50
    static let maxBytes = 64 * 1024
    static let persistPreferenceKey = "clipboard.persist"

    private(set) var items: [ClipboardEntry] = []

    @discardableResult
    mutating func record(_ text: String, source: ClipboardSource, at date: Date = Date()) -> Bool {
        guard !text.isEmpty, text.utf8.count <= Self.maxBytes else { return false }
        items.removeAll { $0.text == text }
        items.insert(ClipboardEntry(text: text, source: source, createdAt: date), at: 0)
        if items.count > Self.maxItems {
            items = Array(items.prefix(Self.maxItems))
        }
        return true
    }

    func filtered(by query: String) -> [ClipboardEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        let needle = trimmed.lowercased()
        return items.filter { $0.text.lowercased().contains(needle) }
    }

    mutating func remove(id: UUID) {
        items.removeAll { $0.id == id }
    }

    mutating func clear() {
        items.removeAll()
    }

    func encode() throws -> Data {
        try JSONEncoder().encode(self)
    }

    static func decode(_ data: Data) -> ClipboardHistory {
        guard let decoded = try? JSONDecoder().decode(ClipboardHistory.self, from: data) else {
            return ClipboardHistory()
        }
        var clean = ClipboardHistory()
        for entry in decoded.items.prefix(Self.maxItems).reversed() {
            if !entry.text.isEmpty, entry.text.utf8.count <= Self.maxBytes {
                clean.items.insert(entry, at: 0)
            }
        }
        return clean
    }
}
