import Foundation

/// Dictated words never glue onto the text around them, and never leave a double space: a space goes in front when
/// the character before the caret is a word character, and every utterance ends with one, so typing or dictating
/// right after it starts a new word.
enum DictationSpacing {
    /// After these a dictated word starts with no space: `(word`, `"word`, `/path`.
    static let openers: Set<Character> = ["(", "[", "{", "\"", "'", "/"]
    /// Dictated text starting with these attaches to what comes before: `word.`, `word,`.
    static let closers: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}"]

    /// Whether text dictated right after `before` (nil: the start of the field, or unknown) needs a space in front
    /// of it, judging by that character alone.
    static func spaceAfter(_ before: Character?) -> Bool {
        guard let before else { return false }
        return !before.isWhitespace && !before.isNewline && !openers.contains(before)
    }

    /// Whether `text` may take a leading space at all (it does not start with a space or with closing punctuation).
    static func takesLeadingSpace(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return !first.isWhitespace && !first.isNewline && !closers.contains(first)
    }

    /// `text` with a single trailing space (unless it already ends with whitespace).
    static func trailing(_ text: String) -> String {
        guard let last = text.last, !last.isWhitespace, !last.isNewline else { return text }
        return text + " "
    }

    /// The text to insert for an utterance dictated right after `before`.
    static func spaced(_ text: String, before: Character?) -> String {
        guard !text.isEmpty else { return text }
        let tail = trailing(text)
        return spaceAfter(before) && takesLeadingSpace(text) ? " " + tail : tail
    }

    /// The two candidates a page picks between once it reads the character before its caret: (no lead, with lead).
    static func candidates(_ text: String) -> (plain: String, led: String) {
        let tail = trailing(text)
        return (tail, takesLeadingSpace(text) ? " " + tail : tail)
    }

    /// The character a terminal row shows in cell `column`, from the row's text and each cell's width (2 for the
    /// first cell of a wide character, 0 for its second); a blank past the end of the text.
    static func character(atColumn column: Int, text: String, cellWidths: [Int]) -> Character? {
        guard column >= 0 else { return nil }
        var cell = 0
        for c in text {
            let width = cell < cellWidths.count ? max(1, cellWidths[cell]) : 1
            if column < cell + width { return c == "\u{0}" ? " " : c }
            cell += width
        }
        return " "
    }
}
