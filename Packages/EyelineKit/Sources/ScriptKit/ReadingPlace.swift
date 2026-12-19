import Foundation

/// Spoken words before each token, for progress measured in what the speaker says. Headings and cues are shown but
/// not said, so they do not count.
public struct SpokenWordCounts: Sendable, Equatable {
    /// One entry per token, and one more for the end.
    private let before: [Int]

    public init(_ tokens: [ScriptToken]) {
        var counts = [0]
        counts.reserveCapacity(tokens.count + 1)
        for token in tokens { counts.append(counts[counts.count - 1] + (token.kind == .spoken ? 1 : 0)) }
        before = counts
    }

    /// Spoken words before `position`, a place in token units that may fall part-way through a word.
    public func words(before position: Double) -> Double {
        let clamped = min(max(position, 0), Double(before.count - 1))
        let index = Int(clamped)
        guard index < before.count - 1 else { return Double(before[index]) }
        return Double(before[index]) + (clamped - Double(index)) * Double(before[index + 1] - before[index])
    }

    /// How far `position` is through the spoken words of `range`: 0 at its first spoken word, 1 after its last.
    public func fraction(at position: Double, within range: Range<Int>) -> Double {
        let lower = min(range.lowerBound, before.count - 1)
        let upper = min(range.upperBound, before.count - 1)
        let total = Double(before[upper] - before[lower])
        let clamped = min(max(position, Double(lower)), Double(upper))
        guard total > 0 else { return clamped >= Double(upper) && upper > lower ? 1 : 0 }
        return (words(before: clamped) - Double(before[lower])) / total
    }
}

extension ParsedScript {
    /// The token that puts `words` spoken words of `section` before the reading line: its spoken word number `words`,
    /// counted from zero, or the section's end once `words` reaches its count. Cues and headings are passed over.
    public func token(atWord words: Int, inSection section: Int) -> Int {
        let range = sections[section].tokens
        let spoken = range.filter { tokens[$0].kind == .spoken }
        return spoken.indices.contains(max(words, 0)) ? spoken[max(words, 0)] : range.upperBound
    }

    /// Tokens as the prompter shows them, as plain text: a heading on a line of its own after `# `, a blank line between
    /// paragraphs, and cues in their square brackets.
    public func text(of range: Range<Int>) -> String {
        var text = ""
        var previous: ScriptToken.Kind?
        for token in tokens[range.clamped(to: tokens.indices)] {
            let opensHeading = token.kind == .heading && previous != .heading
            if !text.isEmpty {
                if opensHeading || (token.kind != .heading && token.startsParagraph && previous != .heading) {
                    text += "\n\n"
                } else if previous == .heading && token.kind != .heading {
                    text += "\n"
                } else {
                    text += " "
                }
            }
            if opensHeading { text += "# " }
            text += token.text
            previous = token.kind
        }
        return text
    }

    /// The sentence that holds `token`, and up to `following` sentences after it, inside `bounds`. A sentence ends at a
    /// word ending in `.`, `!` or `?`, or where a paragraph or heading begins, and counts only if it has a spoken word:
    /// cues and headings between sentences are kept in place but take no place among them. At most `limit` tokens past `token`.
    public func sentences(at token: Int, following: Int, within bounds: Range<Int>, limit: Int = 80) -> Range<Int> {
        let bounds = bounds.clamped(to: tokens.indices)
        guard !bounds.isEmpty else { return bounds }
        let here = min(max(token, bounds.lowerBound), bounds.upperBound - 1)
        func startsBlock(_ index: Int) -> Bool {
            tokens[index].kind == .heading ? index == 0 || tokens[index - 1].kind != .heading : tokens[index].startsParagraph
        }
        func endsSentence(_ index: Int) -> Bool {
            let word = tokens[index].text.reversed().drop { "\"'”’)]»".contains($0) }
            return word.first.map { ".!?".contains($0) } ?? false
        }
        var start = here
        while start > bounds.lowerBound, !startsBlock(start), !endsSentence(start - 1) { start -= 1 }
        var ended = 0
        var spoken = tokens[start..<here].contains { $0.kind == .spoken }
        var end = here
        while end < bounds.upperBound, end - here < limit {
            if tokens[end].kind == .spoken { spoken = true }
            let boundary = endsSentence(end) || (end + 1 < bounds.upperBound && startsBlock(end + 1))
            end += 1
            if boundary, spoken {
                ended += 1
                spoken = false
                if ended > following { break }
            }
        }
        return start..<end
    }
}
