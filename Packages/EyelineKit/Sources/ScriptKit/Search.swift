import Foundation

/// A place in a script where the search text appears.
public struct SearchMatch: Sendable, Equatable, Hashable {
    /// The line it is on, trimmed of Markdown marks and cut down around the match.
    public var excerpt: String
    /// The matched text within `excerpt`.
    public var excerptRange: Range<String.Index>
    /// Where the match is in the script's Markdown, in UTF-16 units, for selecting it in the editor.
    public var location: Int
    public var length: Int
}

public enum ScriptSearch {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public static func titleMatches(_ query: String, title: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !query.isEmpty && title.range(of: query, options: options) != nil
    }

    /// Matches in the body, one per line, in order, at most `limit`.
    public static func matches(of query: String, in body: String, limit: Int = 3) -> [SearchMatch] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var results: [SearchMatch] = []
        var searchStart = body.startIndex
        while results.count < limit, let found = body.range(of: query, options: options, range: searchStart..<body.endIndex) {
            let line = body.lineRange(for: found)
            results.append(match(found, line: line, in: body))
            searchStart = line.upperBound
        }
        return results
    }

    private static func match(_ found: Range<String.Index>, line: Range<String.Index>, in body: String) -> SearchMatch {
        var text = String(body[line]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Headings read better without their marks.
        if text.hasPrefix("#") { text = text.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
        let matched = String(body[found])
        // Long lines are cut to a window around the match, at word boundaries.
        if let range = text.range(of: matched, options: options), text.distance(from: text.startIndex, to: range.lowerBound) > 40 {
            let cut = text.index(range.lowerBound, offsetBy: -30)
            let start = text[cut..<range.lowerBound].firstIndex(of: " ").map { text.index(after: $0) } ?? cut
            text = "…" + text[start...]
        }
        if let range = text.range(of: matched, options: options), text.distance(from: range.upperBound, to: text.endIndex) > 60 {
            let cut = text.index(range.upperBound, offsetBy: 50)
            let end = text[range.upperBound..<cut].lastIndex(of: " ") ?? cut
            text = text[..<end] + "…"
        }
        let range = text.range(of: matched, options: options) ?? text.startIndex..<text.startIndex
        return SearchMatch(excerpt: text, excerptRange: range, location: offset(found.lowerBound, in: body), length: body[found].utf16.count)
    }

    private static func offset(_ index: String.Index, in text: String) -> Int {
        text.utf16.distance(from: text.startIndex, to: index)
    }
}

/// Ranks cards for the quick-jump field: a card number, then titles that start with the text, then titles
/// with a word that starts with it, then titles that contain it, then cards whose words contain it.
public enum CardSearch {
    public struct Card: Sendable, Equatable {
        public var title: String
        public var text: String

        public init(title: String, text: String) {
            self.title = title
            self.text = text
        }
    }

    public static func rank(_ query: String, in cards: [Card]) -> [Int] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return Array(cards.indices) }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

        func score(_ card: Card, at index: Int) -> Int? {
            if Int(query) == index + 1 { return 0 }
            if let range = card.title.range(of: query, options: options) {
                if range.lowerBound == card.title.startIndex { return 1 }
                let previous = card.title[card.title.index(before: range.lowerBound)]
                return previous.isWhitespace || previous.isPunctuation ? 2 : 3
            }
            return card.text.range(of: query, options: options) == nil ? nil : 4
        }
        var scored: [(index: Int, score: Int)] = []
        for (index, card) in cards.enumerated() {
            if let score = score(card, at: index) { scored.append((index, score)) }
        }
        // Stable: equal scores keep the order of the cards.
        return scored.sorted { ($0.score, $0.index) < ($1.score, $1.index) }.map(\.index)
    }
}
