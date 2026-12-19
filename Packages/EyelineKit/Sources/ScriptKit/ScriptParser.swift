import Foundation

public struct ScriptToken: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case spoken
        /// Stage direction such as `[pause]`. Shown, never matched against speech.
        case cue
        case heading
    }

    public var text: String
    public var kind: Kind
    public var section: Int
    public var startsParagraph: Bool
    public var isEmphasized: Bool
    /// Where the word starts in the Markdown it was parsed from, in UTF-16 units, as text views count.
    public var sourceOffset: Int

    public init(text: String, kind: Kind = .spoken, section: Int = 0, startsParagraph: Bool = false, isEmphasized: Bool = false, sourceOffset: Int = 0) {
        self.text = text
        self.kind = kind
        self.section = section
        self.startsParagraph = startsParagraph
        self.isEmphasized = isEmphasized
        self.sourceOffset = sourceOffset
    }
}

public struct ScriptSection: Sendable, Equatable {
    public var title: String?
    public var tokens: Range<Int>
    /// Tokens of the body, excluding the heading tokens.
    public var body: Range<Int>
    /// Where the line that opens the section starts in the Markdown, in UTF-16 units.
    public var sourceOffset: Int = 0
}

public struct ParsedScript: Sendable, Equatable {
    public var sections: [ScriptSection]
    public var tokens: [ScriptToken]

    public var spokenWordCount: Int { tokens.lazy.filter { $0.kind == .spoken }.count }

    public func spokenWordCount(in section: Int) -> Int {
        tokens[sections[section].tokens].lazy.filter { $0.kind == .spoken }.count
    }

    public func estimatedDuration(wordsPerMinute: Double) -> TimeInterval {
        Double(spokenWordCount) / max(wordsPerMinute, 1) * 60
    }

    public func estimatedDuration(of section: Int, wordsPerMinute: Double) -> TimeInterval {
        Double(spokenWordCount(in: section)) / max(wordsPerMinute, 1) * 60
    }

    /// The section that holds a place in the Markdown, such as the caret in the editor.
    public func section(atSourceOffset offset: Int) -> Int {
        sections.lastIndex { $0.sourceOffset <= offset } ?? 0
    }

    /// The token at or just before a place in the Markdown.
    public func token(atSourceOffset offset: Int) -> Int {
        var low = 0
        var high = tokens.count
        while low < high {
            let middle = (low + high) / 2
            if tokens[middle].sourceOffset <= offset { low = middle + 1 } else { high = middle }
        }
        return max(low - 1, 0)
    }

    /// This script followed by `other`'s sections, as one deck. Sections and tokens of `other` are renumbered.
    public func appending(_ other: ParsedScript) -> ParsedScript {
        let sectionShift = sections.count
        let tokenShift = tokens.count
        var result = self
        result.tokens += other.tokens.map { token in
            var token = token
            token.section += sectionShift
            return token
        }
        result.sections += other.sections.map { section in
            var section = section
            section.tokens = (section.tokens.lowerBound + tokenShift)..<(section.tokens.upperBound + tokenShift)
            section.body = (section.body.lowerBound + tokenShift)..<(section.body.upperBound + tokenShift)
            return section
        }
        return result
    }

    public func title(of section: Int) -> String {
        if let title = sections[section].title, !title.isEmpty { return title }
        let preview = tokens[sections[section].body].prefix(5).map(\.text).joined(separator: " ")
        return preview.isEmpty ? "Untitled" : preview
    }
}

public enum ScriptParser {
    /// Headings and `---` lines start a section. Blank lines start a paragraph.
    /// `[bracketed text]` is a cue. `*emphasis*` markers are removed and remembered.
    public static func parse(_ markdown: String) -> ParsedScript {
        var tokens: [ScriptToken] = []
        var sections: [ScriptSection] = []
        var sectionStart = 0
        var bodyStart = 0
        var title: String?
        var sectionOffset = 0
        var paragraphPending = true
        var inCue = false
        var inEmphasis = false

        let (body, removed) = stripComments(markdown)
        /// Offsets in the text without comments, mapped back to the Markdown as written.
        func source(_ offset: Int) -> Int {
            offset + removed.lazy.filter { $0.at <= offset }.reduce(0) { $0 + $1.length }
        }
        func offset(of index: Substring.Index, in line: Substring, lineStart: Int) -> Int {
            source(lineStart + line.utf16.distance(from: line.startIndex, to: index))
        }

        func closeSection() {
            guard tokens.count > sectionStart || title != nil else { return }
            sections.append(ScriptSection(title: title, tokens: sectionStart..<tokens.count, body: bodyStart..<tokens.count, sourceOffset: sectionOffset))
        }

        func openSection(title newTitle: Substring?, at lineOffset: Int, line: Substring, lineStart: Int) {
            closeSection()
            sectionStart = tokens.count
            sectionOffset = lineOffset
            title = newTitle.map { $0.trimmingCharacters(in: .whitespaces) }
            if let newTitle {
                for word in newTitle.split(whereSeparator: \.isWhitespace) {
                    tokens.append(ScriptToken(text: String(word), kind: .heading, section: sections.count, startsParagraph: tokens.count == sectionStart, sourceOffset: offset(of: word.startIndex, in: line, lineStart: lineStart)))
                }
            }
            bodyStart = tokens.count
            paragraphPending = true
            inCue = false
            inEmphasis = false
        }

        var lineStart = 0
        for rawLine in body.split(separator: "\n", omittingEmptySubsequences: false) {
            defer { lineStart += rawLine.utf16.count + 1 }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                paragraphPending = true
                continue
            }
            let lineOffset = source(lineStart)
            if line.allSatisfy({ $0 == "-" }) && line.count >= 3 {
                openSection(title: nil, at: lineOffset, line: rawLine, lineStart: lineStart)
                continue
            }
            let content = rawLine.drop { $0.isWhitespace }
            if content.hasPrefix("#") {
                openSection(title: content.drop(while: { $0 == "#" }), at: lineOffset, line: rawLine, lineStart: lineStart)
                continue
            }
            if tokens.isEmpty && sections.isEmpty && title == nil { sectionOffset = lineOffset }
            var text = content
            if let marker = listMarkerLength(text) { text = text.dropFirst(marker) }

            for rawWord in text.split(whereSeparator: \.isWhitespace) {
                var word = String(rawWord)
                let opensCue = word.hasPrefix("[")
                let closesCue = word.contains("]")
                if opensCue { inCue = true }

                var emphasized = inEmphasis
                if !inCue {
                    let leading = word.prefix(while: { $0 == "*" || $0 == "_" }).count
                    if leading > 0 {
                        word.removeFirst(leading)
                        inEmphasis.toggle()
                        emphasized = true
                    }
                    let trailingMarkers = word.reversed().prefix(while: { $0 == "*" || $0 == "_" || ".,;:!?".contains($0) })
                    if trailingMarkers.contains(where: { $0 == "*" || $0 == "_" }) {
                        word.removeAll(where: { $0 == "*" || $0 == "_" })
                        inEmphasis = false
                        emphasized = true
                    }
                }
                guard !word.isEmpty else { continue }

                tokens.append(ScriptToken(
                    text: word,
                    kind: inCue ? .cue : .spoken,
                    section: sections.count,
                    startsParagraph: paragraphPending,
                    isEmphasized: emphasized,
                    sourceOffset: offset(of: rawWord.startIndex, in: rawLine, lineStart: lineStart)
                ))
                paragraphPending = false
                if inCue && closesCue { inCue = false }
            }
        }
        closeSection()
        if sections.isEmpty {
            sections = [ScriptSection(title: nil, tokens: 0..<0, body: 0..<0)]
        }
        return ParsedScript(sections: sections, tokens: tokens)
    }

    /// The text without `<!-- comments -->`, and where each was removed: its offset in the result and its length, in UTF-16 units.
    private static func stripComments(_ text: String) -> (String, [(at: Int, length: Int)]) {
        var result = text
        var removed: [(at: Int, length: Int)] = []
        while let open = result.range(of: "<!--") {
            let close = result.range(of: "-->", range: open.upperBound..<result.endIndex)
            let range = open.lowerBound..<(close?.upperBound ?? result.endIndex)
            removed.append((result.utf16.distance(from: result.startIndex, to: range.lowerBound), result[range].utf16.count))
            result.removeSubrange(range)
        }
        return (result, removed)
    }

    private static func listMarkerLength(_ line: Substring) -> Int? {
        for marker in ["- ", "* ", "• "] where line.hasPrefix(marker) { return marker.count }
        let digits = line.prefix(while: \.isNumber)
        if !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") { return digits.count + 2 }
        return nil
    }
}
