import Foundation

struct NoteDocument: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let url: URL
    let modified: Date
}

enum MarkdownLineKind: Equatable {
    case heading(Int)
    case bullet
    case checklist(Bool)
    case quote
    case codeFence
    case codeBody
    case rule
    case body
}

enum NotesStore {
    static let folderName = "notes"

    static func directory(in documents: URL) -> URL {
        documents.appendingPathComponent(folderName, isDirectory: true)
    }

    static func sanitizedID(_ raw: String) -> String {
        let filtered = raw
            .lowercased()
            .replacingOccurrences(of: ".md", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        return filtered.isEmpty ? "note" : String(filtered.prefix(64))
    }

    static func url(for id: String, in documents: URL) -> URL {
        directory(in: documents).appendingPathComponent(sanitizedID(id) + ".md")
    }

    static func list(in documents: URL) -> [NoteDocument] {
        let dir = directory(in: documents)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return files.compactMap { file -> NoteDocument? in
            guard file.pathExtension.lowercased() == "md" else { return nil }
            let id = file.deletingPathExtension().lastPathComponent
            let content = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return NoteDocument(id: id, title: extractTitle(from: content, fallback: id), url: file, modified: modified)
        }.sorted { lhs, rhs in
            if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
            return lhs.id < rhs.id
        }
    }

    static func lastNoteID(in documents: URL) -> String? {
        list(in: documents).first?.id
    }

    /// Which note a Notes tile opens. Its own saved address wins unless a tile ahead of it (`heldBefore`, so two restored
    /// tiles on one address resolve the same way every time) holds it; otherwise the latest note, then a scratch note,
    /// each only when NO other open tile holds it (R24c P0-3: checking only earlier tiles let a new tile take a note a
    /// later tile had open, and two editors on one file lost text).
    static func initialNoteID(address: String?, latest: String?, heldBefore: Set<String>? = nil, heldByOthers: Set<String>,
                              tileID: UUID) -> String {
        let addressBlockers = heldBefore ?? heldByOthers
        if let address, !address.isEmpty, !addressBlockers.contains(sanitizedID(address)) { return sanitizedID(address) }
        if let latest, !latest.isEmpty, !heldByOthers.contains(sanitizedID(latest)) { return sanitizedID(latest) }
        return scratchID(for: tileID, avoiding: heldByOthers)
    }

    /// What the footer and the note list call a note: its file name, but a tile's scratch note (a random id) reads
    /// "Scratch note".
    static func displayName(_ id: String) -> String {
        if id.isEmpty { return "note.md" }
        return isScratch(id) ? "Scratch note" : id + ".md"
    }

    static func isScratch(_ id: String) -> Bool {
        guard id.hasPrefix("scratch-") else { return false }
        let tail = id.dropFirst("scratch-".count)
        return (tail.count == 8 || tail.count == 36) && tail.allSatisfy { $0.isHexDigit || $0 == "-" }
    }

    /// The scratch note of a tile: "scratch-" and the first 8 of its id, or the whole id if another tile holds that.
    static func scratchID(for tileID: UUID, avoiding held: Set<String>) -> String {
        let short = "scratch-" + String(tileID.uuidString.prefix(8)).lowercased()
        return held.contains(short) ? "scratch-" + tileID.uuidString.lowercased() : short
    }

    /// The address every new Notes tile is created with, on every route (⌥O, AppGrid, Omarchy Menu, the note picker,
    /// the control API): the requested note, else the latest, else a scratch note; never one another tile holds.
    static func newTileAddress(requested: String?, latest: String?, held: Set<String>, tileID: UUID) -> String {
        if let requested, !requested.isEmpty, !held.contains(sanitizedID(requested)) { return sanitizedID(requested) }
        return initialNoteID(address: nil, latest: latest, heldByOthers: held, tileID: tileID)
    }

    /// The open address of every Notes tile, workspaces in order, then the scratchpad.
    static func notesTiles(in desk: Desktop) -> [Tile] {
        var tiles = desk.spaces.flatMap { $0.root?.tiles ?? [] }
        if let pad = desk.scratchpad?.tile { tiles.append(pad) }
        return tiles.filter { $0.kind == .notes }
    }

    /// R24c P0-3: restored state with two Notes tiles on one address (an older build, a crash mid-claim) is fixed on
    /// load: the first tile in desk order keeps the note and every later one gets its own scratch note, before any
    /// editor opens, so two tiles can never open the same file.
    static func deduplicated(_ desk: Desktop) -> Desktop {
        var desk = desk
        var held = Set(notesTiles(in: desk).compactMap { $0.address.map(sanitizedID) })
        var seen = Set<String>()
        func fix(_ tile: Tile) -> String? {
            guard tile.kind == .notes, let address = tile.address, !address.isEmpty else { return nil }
            let id = sanitizedID(address)
            if seen.insert(id).inserted { return nil }
            let fresh = scratchID(for: tile.id, avoiding: held)
            held.insert(fresh); seen.insert(fresh)
            return fresh
        }
        for i in desk.spaces.indices {
            for tile in desk.spaces[i].root?.tiles ?? [] {
                guard let fresh = fix(tile) else { continue }
                desk.spaces[i].root = desk.spaces[i].root?.replacing(tile.id) { var t = $0; t.address = fresh; return .leaf(t) }
            }
        }
        if let pad = desk.scratchpad?.tile, let fresh = fix(pad) { desk.scratchpad?.tile.address = fresh }
        return desk
    }

    /// The address a new Notes tile opens with: the latest note, unless an open tile already has it (R24b P0-3).
    static func openAddress(latest: String?, held: Set<String>) -> String? {
        guard let latest, !latest.isEmpty, !held.contains(sanitizedID(latest)) else { return nil }
        return latest
    }

    /// Note ids held by every Notes tile other than `tileID`, across workspaces and the scratchpad.
    static func heldNoteIDs(in desk: Desktop, excluding tileID: UUID) -> Set<String> {
        var tiles = desk.spaces.flatMap { $0.root?.tiles ?? [] }
        if let pad = desk.scratchpad?.tile { tiles.append(pad) }
        return Set(tiles.compactMap { tile in
            guard tile.kind == .notes, tile.id != tileID, let address = tile.address, !address.isEmpty else { return nil }
            return sanitizedID(address)
        })
    }

    /// Note ids held by the Notes tiles ahead of `tileID` (workspaces in order, then the scratchpad). A tile reloading
    /// its note yields only to these, so when two restored tiles share one address the first keeps it and the second
    /// moves to another note, and a tile re-appearing never gives up the note it already has (R24b P0-3).
    static func heldNoteIDs(in desk: Desktop, before tileID: UUID) -> Set<String> {
        var tiles = desk.spaces.flatMap { $0.root?.tiles ?? [] }
        if let pad = desk.scratchpad?.tile { tiles.append(pad) }
        guard let index = tiles.firstIndex(where: { $0.id == tileID }) else { return heldNoteIDs(in: desk, excluding: tileID) }
        return Set(tiles[..<index].compactMap { tile in
            guard tile.kind == .notes, let address = tile.address, !address.isEmpty else { return nil }
            return sanitizedID(address)
        })
    }

    /// A tile writes its buffer only when it differs from what it last loaded or saved, so closing an untouched tile
    /// can never clobber a note another tile just saved.
    /// Batch B r4: by bytes. `!=` on a 3 MB note took the Unicode-normalising compare (~150 ms on the main thread).
    static func needsSave(content: String, lastSaved: String?) -> Bool {
        guard let lastSaved else { return true }
        return !NotesTextSync.same(content, lastSaved)
    }

    static func load(id: String, in documents: URL) -> String {
        let file = url(for: id, in: documents)
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    @discardableResult
    static func save(id: String, content: String, in documents: URL) throws -> URL {
        let dir = directory(in: documents)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = url(for: id, in: documents)
        try Data(content.utf8).write(to: file, options: [.atomic, .completeFileProtection])
        return file
    }

    static func createNew(in documents: URL, stem: String? = nil, initialContent: String = "# Scratchpad\n\n") throws -> NoteDocument {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = sanitizedID(stem ?? "note-\(formatter.string(from: Date()))")
        var candidate = base
        var suffix = 2
        while FileManager.default.fileExists(atPath: url(for: candidate, in: documents).path) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        let file = try save(id: candidate, content: initialContent, in: documents)
        return NoteDocument(
            id: candidate,
            title: extractTitle(from: initialContent, fallback: candidate),
            url: file,
            modified: Date()
        )
    }

    static func delete(id: String, in documents: URL) throws {
        let file = url(for: id, in: documents)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Batch B r4: stops at the first line with words. Splitting the whole note into lines first cost ~18 ms per
    /// change on a 3 MB note.
    static func extractTitle(from content: String, fallback: String) -> String {
        var start = content.startIndex
        while start < content.endIndex {
            let end = content[start...].firstIndex(where: \.isNewline) ?? content.endIndex
            let trimmed = content[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let stripped = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !stripped.isEmpty { return String(stripped.prefix(48)) }
            }
            guard end < content.endIndex else { break }
            start = content.index(after: end)
        }
        return fallback
    }

    /// R24m k-N3: the matches as UTF-16 ranges, found with NSString (linear). Converting each `Range<String.Index>` to an
    /// NSRange walked the note from its start, so Find on a 3 MB note took seconds per key.
    /// R24o k-N3: at most this many matches are highlighted (the count still covers them all). "e" in a 3 MB note is
    /// ~274,000 matches; styling every one stalled the main thread for over 5 s.
    static let highlightLimit = 25_000

    static func searchRanges(query: String, in text: NSString, limit: Int = .max) -> [NSRange] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var matches: [NSRange] = []
        var cursor = 0
        while cursor < text.length, matches.count < limit {
            let found = text.range(of: needle, options: [.caseInsensitive], range: NSRange(location: cursor, length: text.length - cursor))
            guard found.location != NSNotFound, found.length > 0 else { break }
            matches.append(found)
            cursor = found.location + found.length
        }
        return matches
    }

    /// r24o P0-2: Find's highlights after an edit that restyled whole lines `span` (new offsets; `delta` = new length - old
    /// length). Matches before the span stay, matches after it move by `delta`, and those inside are replaced by `fresh`
    /// (the span searched again). Typing with Find open on a 3 MB note re-searched and re-highlighted the whole note per key.
    static func shiftedSearchRanges(_ old: [NSRange], span: NSRange, delta: Int, fresh: [NSRange]) -> [NSRange] {
        let oldSpanEnd = NSMaxRange(span) - delta
        var out = old.filter { NSMaxRange($0) <= span.location }
        out.append(contentsOf: fresh)
        out.append(contentsOf: old.filter { $0.location >= oldSpanEnd }.map { NSRange(location: $0.location + delta, length: $0.length) })
        return out
    }

    /// How many times `query` occurs, without keeping the ranges (the Find count runs on every push of a big note).
    static func countMatches(query: String, in text: NSString) -> Int {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return 0 }
        var count = 0, cursor = 0
        while cursor < text.length {
            let found = text.range(of: needle, options: [.caseInsensitive], range: NSRange(location: cursor, length: text.length - cursor))
            guard found.location != NSNotFound, found.length > 0 else { break }
            count += 1
            cursor = found.location + found.length
        }
        return count
    }

    /// R24m k-N3: how long Find waits after the last key before searching: at once in a small note, 0.25 s in a large one.
    static func findDelay(length: Int) -> TimeInterval { NotesLiveSync.defers(length: length) ? 0.25 : 0 }

    static func search(query: String, in text: String) -> [Range<String.Index>] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var matches: [Range<String.Index>] = []
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text.range(of: needle, options: [.caseInsensitive], range: cursor..<text.endIndex) {
            matches.append(range)
            cursor = range.upperBound
        }
        return matches
    }

    /// Classifies each line of a Markdown document for lightweight monospace highlighting.
    static func classifyLines(_ text: String) -> [MarkdownLineKind] {
        var inCodeFence = false
        return text.components(separatedBy: .newlines).map { classifyLine($0, inCodeFence: &inCodeFence) }
    }

    /// One line, given whether a code fence is open before it (updated to the state after it).
    static func classifyLine(_ line: String, inCodeFence: inout Bool) -> MarkdownLineKind {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCodeFence.toggle()
                return .codeFence
            }
            if inCodeFence { return .codeBody }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" { return .rule }
            let hashes = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).hasPrefix(" ") {
                return .heading(hashes)
            }
            if trimmed.hasPrefix("> ") || trimmed == ">" { return .quote }
            if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("* [x] ") {
                return .checklist(true)
            }
            if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
                return .checklist(false)
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                return .bullet
            }
            if let dot = trimmed.firstIndex(of: "."),
               dot > trimmed.startIndex,
               trimmed[..<dot].allSatisfy(\.isNumber),
               trimmed[trimmed.index(after: dot)...].hasPrefix(" ") {
                return .bullet
            }
            return .body
    }
}

/// R24i n-NEW-P0-1: the Notes editor re-highlighted the whole note on every key (O(note) attribute rebuild plus a full
/// `attributedText` reset and re-layout), so a long note fell behind fast typing. This cache keeps each "\n"-separated
/// line's kind, the fence state after it, and where it starts; an edit replaces only the lines it touched and says
/// which lines need restyling. When the edit flips the fence state for the lines after it (typing or deleting ```),
/// it answers nil and the caller does one full pass.
struct NotesLineCache: Equatable {
    private(set) var kinds: [MarkdownLineKind] = []
    private(set) var fenceAfter: [Bool] = []
    /// UTF-16 offset where each line starts.
    private(set) var lineStarts: [Int] = []
    private(set) var length = 0

    /// Batch B r3 P0-6: one pass over the UTF-16 units. Splitting a 3 MB note into 85,000 Strings to classify each
    /// took ~460 ms of the ~530 ms restyle on ⌥O; a line whose first non-blank unit cannot start Markdown (a letter,
    /// most punctuation) is body text without building its String. Anything else goes through `classifyLine`.
    init(text: NSString) {
        let count = text.length
        var units = [unichar](repeating: 0, count: count)
        units.withUnsafeMutableBufferPointer { text.getCharacters($0.baseAddress!, range: NSRange(location: 0, length: count)) }
        var fence = false
        var start = 0
        let newline = unichar(UInt8(ascii: "\n")), space = unichar(UInt8(ascii: " ")), tab = unichar(UInt8(ascii: "\t"))
        kinds.reserveCapacity(count / 32); fenceAfter.reserveCapacity(count / 32); lineStarts.reserveCapacity(count / 32)
        while true {
            var end = start
            while end < count, units[end] != newline { end += 1 }
            var first = start
            while first < end, units[first] == space || units[first] == tab { first += 1 }
            let kind: MarkdownLineKind
            if first == end {
                kind = fence ? .codeBody : .body
            } else if Self.plainStart(units[first]) {
                kind = fence ? .codeBody : .body
            } else {
                let line = units.withUnsafeBufferPointer { String(utf16CodeUnits: $0.baseAddress! + start, count: end - start) }
                kind = NotesStore.classifyLine(line, inCodeFence: &fence)
            }
            kinds.append(kind)
            fenceAfter.append(fence)
            lineStarts.append(start)
            if end >= count { break }
            start = end + 1
        }
        length = count
    }

    /// An ASCII unit no Markdown line form starts with (fences, rules, headings, quotes, lists, numbered items).
    static func plainStart(_ unit: unichar) -> Bool {
        guard unit < 0x80 else { return false }
        switch UInt8(unit) {
        case UInt8(ascii: "`"), UInt8(ascii: "~"), UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "#"),
             UInt8(ascii: ">"), UInt8(ascii: "+"), UInt8(ascii: "0")...UInt8(ascii: "9"): return false
        default: return true
        }
    }

    /// The line holding UTF-16 offset `location` (binary search; a location at a line's end belongs to that line).
    func line(at location: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// `range` (old text) was replaced by `replacementLength` UTF-16 units, giving `text`. Returns the lines (indices in
    /// the new text) to restyle, or nil when a full pass is needed (the edit does not match this cache, or it changed
    /// the fence state seen by the lines after it). Work is O(touched lines) plus an integer shift of later starts.
    mutating func apply(range: NSRange, replacementLength: Int, to text: NSString) -> Range<Int>? {
        guard range.location >= 0, range.location + range.length <= length,
              text.length == length - range.length + replacementLength, !lineStarts.isEmpty else { return nil }
        let first = line(at: range.location)
        let last = line(at: range.location + range.length)
        let start = lineStarts[first]
        // The new text of the touched lines: from the first line's start to the end of the line the replacement ends in.
        var end = range.location + replacementLength
        let newline = UInt16(UInt8(ascii: "\n"))
        while end < text.length, text.character(at: end) != newline { end += 1 }
        let segment = text.substring(with: NSRange(location: start, length: end - start))
        var fence = first > 0 ? fenceAfter[first - 1] : false
        var newKinds: [MarkdownLineKind] = [], newFence: [Bool] = [], newStarts: [Int] = []
        var offset = start
        for line in segment.components(separatedBy: "\n") {
            newKinds.append(NotesStore.classifyLine(line, inCodeFence: &fence))
            newFence.append(fence)
            newStarts.append(offset)
            offset += (line as NSString).length + 1
        }
        if fence != fenceAfter[last] { return nil }
        let delta = replacementLength - range.length
        kinds.replaceSubrange(first...last, with: newKinds)
        fenceAfter.replaceSubrange(first...last, with: newFence)
        lineStarts.replaceSubrange(first...last, with: newStarts)
        if delta != 0 {
            for index in (first + newStarts.count)..<lineStarts.count { lineStarts[index] += delta }
        }
        length = text.length
        return first..<(first + newKinds.count)
    }

    /// The UTF-16 range of line `index` (without its newline).
    func range(ofLine index: Int) -> NSRange {
        let start = lineStarts[index]
        let end = index + 1 < lineStarts.count ? lineStarts[index + 1] - 1 : length
        return NSRange(location: start, length: end - start)
    }
}

/// R24b n-N2: the Notes editor's first-responder rule. Only losing tile focus resigns it; an open Find bar merely stops
/// the editor from grabbing focus back, so typing after tapping into the note is never cut off.
enum NotesEditorFocus {
    enum Action: Equatable { case claim, resign, keep }
    static func action(tileFocused: Bool, claims: Bool, isFirstResponder: Bool) -> Action {
        if !tileFocused { return isFirstResponder ? .resign : .keep }
        return claims && !isFirstResponder ? .claim : .keep
    }

    /// R24c n-NEW-1: at a later chance (window attach, app or scene active, key window, refocus) the editor claims again
    /// when its tile still wants it and it is in a window but not yet first responder. No time limit, so a cold launch
    /// that takes seconds still ends with the restored Notes tile taking keys.
    static func reclaims(wanted: Bool, isFirstResponder: Bool, inWindow: Bool) -> Bool {
        wanted && inWindow && !isFirstResponder
    }
}

/// R24d n-NEW-1: unsaved Notes text, per tile, kept where the shell can write it out. ⌥W removed a Notes tile at once
/// but its text was written only in `.onDisappear`, after the close transition; an ⌥O inside that gap loaded the stale
/// file and the old tile's late save was then overwritten. Every edit is recorded here, the close action (and the
/// "notes" action, a workspace switch, the app leaving) writes it out synchronously first, and the tile's own late
/// flush sees the text already went out.
final class NotesBuffers {
    struct Buffer: Equatable { var noteID: String; var content: String }
    private(set) var dirty: [UUID: Buffer] = [:]
    private var written: [UUID: Buffer] = [:]
    /// R24e f-N3: each open editor's live text, read at flush time so keys the SwiftUI copy has not caught up to are kept.
    private var live: [UUID: () -> String?] = [:]
    /// R24f n-P0-1: tiles the shell closed. A closing tile's late `onChange` used to put its old text back in `dirty`
    /// after the close wrote it; the next `flushAll` (⌥O, a workspace switch) then wrote that stale copy over newer text.
    private(set) var closed: Set<UUID> = []

    func edited(_ tile: UUID, noteID: String, content: String) {
        guard !noteID.isEmpty, !closed.contains(tile) else { return }
        dirty[tile] = Buffer(noteID: noteID, content: content)
    }

    /// R24j k-NEW-P0-2: a key in a large note, before its text reaches the binding. Marks the tile dirty without
    /// copying or comparing the whole text per key; the close flush reads the live editor (`liveText`) anyway.
    func editedLive(_ tile: UUID, noteID: String) {
        guard !noteID.isEmpty, !closed.contains(tile) else { return }
        if let buffer = dirty[tile], buffer.noteID == noteID { return }
        dirty[tile] = Buffer(noteID: noteID, content: liveText(tile) ?? "")
    }

    func isClosed(_ tile: UUID) -> Bool { closed.contains(tile) }

    /// The shell closes `tile`: its unsaved text goes to disk now, and nothing it does later can queue more.
    @discardableResult
    func close(_ tile: UUID, write: (String, String) throws -> Void) -> Bool {
        let wrote = flush(tile, write: write)
        closed.insert(tile)
        dirty[tile] = nil
        return wrote
    }

    func attach(_ tile: UUID, read: @escaping () -> String?) { live[tile] = read }
    func detach(_ tile: UUID) {
        live[tile] = nil
        if closed.contains(tile) { dirty[tile] = nil; written[tile] = nil }
    }
    func liveText(_ tile: UUID) -> String? { live[tile]?() }

    /// The tile saved by itself: nothing pending.
    func saved(_ tile: UUID) { dirty[tile] = nil; written[tile] = nil }

    /// Writes `tile`'s unsaved text now. True when something was written.
    @discardableResult
    func flush(_ tile: UUID, write: (String, String) throws -> Void) -> Bool {
        guard var buffer = dirty.removeValue(forKey: tile) else { return false }
        if let text = liveText(tile) { buffer.content = text }
        do { try write(buffer.noteID, buffer.content) } catch { dirty[tile] = buffer; return false }
        written[tile] = buffer
        return true
    }

    func flushAll(write: (String, String) throws -> Void) {
        for tile in Array(dirty.keys) where !closed.contains(tile) { flush(tile, write: write) }
    }

    /// The tile's late flush: true when exactly this text already went to disk for it (and forgets it).
    func takeWritten(_ tile: UUID, noteID: String, content: String) -> Bool {
        guard let buffer = written.removeValue(forKey: tile) else { return false }
        return buffer.noteID == noteID && NotesTextSync.same(buffer.content, content)
    }
}

/// R24j k-NEW-P0-2: pushing a large note's whole text to SwiftUI on every key cost O(note size) per key (String
/// compares in SwiftUI, autosave, title and sync checks): ~178 ms per key at 300 KB, ~600 ms at 3 MB. Past `deferLength`
/// UTF-16 units the editor is the source of truth while typing; its text reaches the binding `pushDelay` after the
/// last key, and every reader that must be exact (save, flush, close, copy, send) reads the live editor.
enum NotesLiveSync {
    static let deferLength = 20_000
    static let pushDelay: TimeInterval = 0.35
    static func defers(length: Int) -> Bool { length > deferLength }
    /// R24k k-P1-1: in a large note (non-contiguous layout, line heights estimated) a caret jump of more than this many
    /// units (⌘↓, ⌘↑, a click far away) lays the text out up to the caret first, so the view scrolls to where it is.
    static let caretJump = 4_000
    /// Batch B r3 P0-3: how much text before the caret a jump lays out (a few screens), not all of it.
    static let revealSpan = 20_000
    static func revealsJump(length: Int, from: Int, to: Int) -> Bool { defers(length: length) && abs(to - from) > caretJump }
}

/// R24e f-N3: whether Notes' SwiftUI text should replace what the editor shows. A binding holding text the editor itself
/// pushed earlier is just behind (a focus change re-rendered with a stale copy); writing it back dropped the last keys.
enum NotesTextSync {
    static let memory = 32

    static func overwrites(editor: String, binding: String, pushed: [String]) -> Bool {
        !same(editor, binding) && !pushed.contains(where: { same(binding, $0) })
    }

    static func remember(_ text: String, in pushed: [String]) -> [String] {
        Array((pushed + [text]).suffix(memory))
    }

    /// R24o k-P1: the same string value in memory (one buffer), in O(1). The editor's pushes hand SwiftUI a native
    /// string; SwiftUI hands back that same buffer, so most passes need no 3 MB compare. Short strings are compared.
    static func identical(_ a: String, _ b: String) -> Bool {
        let ua = a.utf8, ub = b.utf8
        if ua.count < 64 || ub.count < 64 { return a == b }
        guard let pa = ua.withContiguousStorageIfAvailable({ ($0.baseAddress, $0.count) }),
              let pb = ub.withContiguousStorageIfAvailable({ ($0.baseAddress, $0.count) }) else { return false }
        return pa.0 == pb.0 && pa.1 == pb.1
    }

    /// Batch B r4: the same text, by bytes: O(1) for one buffer, else a memcmp. `==` takes Swift's Unicode-normalising
    /// path whenever a side is not known to be NFC (a copy of the editor's text), ~150 ms for 3 MB on the main thread.
    /// Byte equality is also what a save needs: a canonically equal text with other bytes is still a change on disk.
    static func same(_ a: String, _ b: String) -> Bool {
        // `identical` compares short strings with `==`; only its buffer check is byte-exact.
        if a.utf8.count >= 64, b.utf8.count >= 64, identical(a, b) { return true }
        var a = a, b = b
        return a.withUTF8 { pa in
            b.withUTF8 { pb in
                pa.count == pb.count && (pa.count == 0 || memcmp(pa.baseAddress!, pb.baseAddress!, pa.count) == 0)
            }
        }
    }

    /// Batch B r4: a native Swift copy of the editor's text in one transcode. `text` hands back a bridged NSString, and
    /// making that contiguous copied it a character at a time (~50 ms per push for 3 MB); the copy is also known ASCII
    /// (or validated UTF-8), so SwiftUI's own compares of it stay on the fast path.
    static func native(_ text: NSString) -> String {
        if let data = text.data(using: String.Encoding.utf8.rawValue) {
            return String(decoding: data, as: UTF8.self)
        }
        var copy = text as String
        copy.makeContiguousUTF8()
        return copy
    }

    enum Decision: Equatable {
        /// The binding is the editor's text: nothing to do.
        case inSync
        /// The binding holds an older push; the editor is ahead (its text reaches the binding by the push).
        case behind
        /// A value from outside (a loaded or switched note) replaces the editor's text.
        case outside
    }

    /// R24o k-P1: the per-pass sync decision without whole-text compares in the common case. `revision` counts the
    /// editor's text changes, `pushedRevision` is the revision the last push carried. Only a binding that is none of
    /// the editor's pushes (by buffer identity) is compared by value, through `editor()`.
    static func decide(binding: String, pushed: [String], revision: Int, pushedRevision: Int, editor: () -> String) -> Decision {
        if let last = pushed.last, identical(binding, last) { return revision == pushedRevision ? .inSync : .behind }
        if pushed.contains(where: { identical(binding, $0) }) { return .behind }
        let live = editor()
        if same(live, binding) { return .inSync }
        return overwrites(editor: live, binding: binding, pushed: pushed) ? .outside : .behind
    }

    /// Batch B r5 P0-1: only a caller that set the text from outside (a load, a switch, a new note) may replace the
    /// editor's text. It says so by bumping `source`; `applied` is the last source the editor took. A binding that
    /// looks foreign without a bump is an old copy of the editor's own text (a stale deferred push, a live read a key
    /// has since passed): it never overwrites, and the editor pushes its newer text over it (`forcePush`).
    /// `source == nil` keeps the value-only decision (an editor without a source).
    static func resolve(_ decision: Decision, source: Int?, applied: Int?) -> (decision: Decision, forcePush: Bool) {
        guard let source else { return (decision, false) }
        if source != applied { return (decision == .inSync ? .inSync : .outside, false) }
        return decision == .outside ? (.behind, true) : (decision, false)
    }
}

/// Batch B r5 P1: a note's text compared byte for byte. Swift's `==` treats canonically equivalent text (é as one
/// code point or as e + accent) as equal, so `.onChange(of: content)` never saw that edit and it was never saved.
struct ByteText: Equatable {
    let text: String
    init(_ text: String) { self.text = text }
    static func == (a: ByteText, b: ByteText) -> Bool { NotesTextSync.same(a.text, b.text) }
}
