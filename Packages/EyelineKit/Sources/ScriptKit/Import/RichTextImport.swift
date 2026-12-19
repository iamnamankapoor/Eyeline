import AppKit
import Foundation

/// Word, RTF and OpenDocument text. AppKit reads the file; this turns its paragraphs into Markdown, keeping
/// headings and short emphasis and dropping the rest of the formatting.
enum RichTextImport {
    struct Paragraph: Equatable {
        struct Run: Equatable {
            var text: String
            var bold = false
            var italic = false
            var size: CGFloat = 12
        }

        var runs: [Run]
        /// From the paragraph style, when the document marks headings that way. 0 when it does not.
        var headerLevel = 0
        var isListItem = false
        /// Word's Title style: the script's title rather than a section.
        var isTitle = false

        var text: String { runs.map(\.text).joined() }
    }

    static func markdown(from attributed: NSAttributedString) -> (title: String?, body: String) {
        markdown(from: paragraphs(in: attributed))
    }

    static func paragraphs(in attributed: NSAttributedString) -> [Paragraph] {
        let string = attributed.string as NSString
        var paragraphs: [Paragraph] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
            guard range.length > 0 else {
                paragraphs.append(Paragraph(runs: []))
                return
            }
            let style = attributed.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            var runs: [Paragraph.Run] = []
            attributed.enumerateAttribute(.font, in: range) { value, runRange, _ in
                let font = value as? NSFont
                let traits = font?.fontDescriptor.symbolicTraits ?? []
                runs.append(Paragraph.Run(
                    text: string.substring(with: runRange),
                    bold: traits.contains(.bold),
                    italic: traits.contains(.italic),
                    size: font?.pointSize ?? 12
                ))
            }
            paragraphs.append(Paragraph(runs: runs, headerLevel: style?.headerLevel ?? 0, isListItem: !(style?.textLists.isEmpty ?? true)))
        }
        return paragraphs
    }

    static func markdown(from paragraphs: [Paragraph]) -> (title: String?, body: String) {
        var paragraphs = paragraphs.map(clean).filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var title: String?
        if let first = paragraphs.first, first.isTitle {
            title = first.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            paragraphs.removeFirst()
        }
        guard !paragraphs.isEmpty else { return (title, "") }

        // The body size is the size most of the text is set in.
        var characters: [CGFloat: Int] = [:]
        for run in paragraphs.flatMap(\.runs) { characters[(run.size * 2).rounded() / 2, default: 0] += run.text.count }
        let bodySize = characters.max { $0.value < $1.value }?.key ?? 12
        // When most paragraphs are bold, bold says nothing about headings.
        let boldIsRare = paragraphs.filter(isAllBold).count * 2 < paragraphs.count

        func isHeading(_ paragraph: Paragraph) -> Bool {
            if paragraph.headerLevel > 0 { return true }
            let text = paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !paragraph.isListItem, text.count <= 120, text.split(whereSeparator: \.isWhitespace).count <= 15,
                  !text.contains("\n"), let last = text.last, !".,;:".contains(last) else { return false }
            let size = paragraph.runs.map(\.size).max() ?? bodySize
            return size >= bodySize * 1.15 || (boldIsRare && isAllBold(paragraph) && size >= bodySize)
        }

        let headingSizes = Set(paragraphs.filter { isHeading($0) && $0.headerLevel == 0 }.compactMap { $0.runs.map(\.size).max() }.filter { $0 >= bodySize * 1.15 })
            .sorted(by: >)
        func level(_ paragraph: Paragraph) -> Int {
            if paragraph.headerLevel > 0 { return min(paragraph.headerLevel, 3) }
            let size = paragraph.runs.map(\.size).max() ?? bodySize
            return min((headingSizes.firstIndex(of: size) ?? headingSizes.count) + 1, 3)
        }

        let blocks = paragraphs.map { paragraph in
            if isHeading(paragraph) {
                let text = paragraph.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return String(repeating: "#", count: level(paragraph)) + " " + text
            }
            return body(paragraph)
        }
        let markdown = blocks.joined(separator: "\n\n")
        if title == nil, let lifted = MarkdownImport.liftTitle(from: markdown) { return (lifted.title, lifted.body) }
        return (title, title == nil ? markdown : MarkdownImport.promoteHeadings(markdown))
    }

    // MARK: Paragraph text

    private static func isAllBold(_ paragraph: Paragraph) -> Bool {
        paragraph.runs.allSatisfy { $0.bold || $0.text.allSatisfy(\.isWhitespace) }
    }

    /// Characters that mean nothing on a prompter: page breaks, tabs, odd spaces, list markers.
    private static func clean(_ paragraph: Paragraph) -> Paragraph {
        var paragraph = paragraph
        for index in paragraph.runs.indices {
            paragraph.runs[index].text = paragraph.runs[index].text
                .replacingOccurrences(of: "\u{2028}", with: "\n")
                .replacingOccurrences(of: "\u{000B}", with: "\n")
                .replacingOccurrences(of: "\u{000C}", with: "")
                .replacingOccurrences(of: "\u{200B}", with: "")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        let marker = paragraph.isListItem ? #"^\s*(?:[•◦▪▫‣⁃●○■□–—\-\*·]|\(?[0-9]{1,3}[.)]|\(?[a-zA-Z][.)])\s+"# : #"^\s*[•◦▪▫‣⁃●○■□]\s+"#
        if let first = paragraph.runs.indices.first(where: { !paragraph.runs[$0].text.allSatisfy(\.isWhitespace) }),
           let range = paragraph.runs[first].text.range(of: marker, options: .regularExpression) {
            paragraph.runs[first].text.removeSubrange(range)
            paragraph.runs.removeFirst(first)
            paragraph.isListItem = true
        }
        for index in paragraph.runs.indices {
            paragraph.runs[index].text = paragraph.runs[index].text.replacingOccurrences(of: "\t", with: " ")
        }
        return paragraph
    }

    /// Emphasis survives only where it is short: a few stressed words, not a bold paragraph.
    private static func body(_ paragraph: Paragraph) -> String {
        var merged: [Paragraph.Run] = []
        for run in paragraph.runs {
            if var last = merged.last, (last.bold, last.italic) == (run.bold, run.italic) || run.text.allSatisfy(\.isWhitespace) {
                last.text += run.text
                merged[merged.count - 1] = last
            } else {
                merged.append(run)
            }
        }
        let visible = paragraph.text.filter { !$0.isWhitespace }.count
        let emphasized = merged.filter { $0.bold || $0.italic }.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
        let keepsEmphasis = emphasized * 2 < visible

        var text = ""
        for run in merged {
            let core = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard keepsEmphasis, run.bold || run.italic, !core.isEmpty, core.split(whereSeparator: \.isWhitespace).count <= 6,
                  let start = run.text.firstIndex(where: { !$0.isWhitespace }) else {
                text += run.text
                continue
            }
            let mark = run.bold ? "**" : "*"
            let trailing = run.text[run.text.index(after: run.text.lastIndex(where: { !$0.isWhitespace })!)...]
            text += run.text[..<start] + mark + core + mark + trailing
        }
        return text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
