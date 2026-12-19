import AppKit
import CoreText
import Foundation

/// A script written out for other apps: Markdown as written, plain text without Markdown marks, or a PDF
/// reading copy to print.
public enum ScriptExport {
    /// The body as written, without Eyeline's front matter. The title is the file name.
    public static func markdown(_ script: Script) -> String {
        script.body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// Headings as plain lines, cues kept in brackets, emphasis marks and comments removed.
    public static func plainText(_ script: Script) -> String {
        blocks(of: script.body).map { block in
            switch block {
            case .heading(let text): text
            case .paragraph(let lines): lines.map { line in line.map(\.text).joined() }.joined(separator: "\n")
            case .cardBreak: ""
            }
        }
        .joined(separator: "\n\n")
        .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    // MARK: PDF

    /// A paginated reading copy: serif text with generous margins, headings set apart, cues in italic,
    /// and page numbers at the foot of each page.
    public static func pdf(_ script: Script, pageSize: CGSize = CGSize(width: 612, height: 792)) -> Data {
        let margin: CGFloat = 72
        let frame = CGRect(x: margin, y: margin + 18, width: pageSize.width - margin * 2, height: pageSize.height - margin * 2 - 18)
        let (text, headings) = attributedText(for: script)
        let framesetter = CTFramesetterCreateWithAttributedString(text)

        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        let info: [CFString: Any] = [kCGPDFContextTitle: script.title, kCGPDFContextCreator: "Eyeline"]
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else { return Data() }

        var start = 0
        var page = 1
        while start < text.length {
            var range = CFRange(location: start, length: 0)
            let path = CGPath(rect: frame, transform: nil)
            var ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0), path, nil)
            range = CTFrameGetVisibleStringRange(ctFrame)
            // A heading never sits alone at the foot of a page: it moves to the next page with its text.
            let end = range.location + range.length
            if end < text.length, let heading = headings.last(where: { $0.location >= start && $0.location < end }),
               NSMaxRange(heading) >= end - 1, heading.location > start {
                ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: heading.location - start), path, nil)
                range = CTFrameGetVisibleStringRange(ctFrame)
            }
            guard range.length > 0 else { break }

            context.beginPDFPage(nil)
            CTFrameDraw(ctFrame, context)
            let number = NSAttributedString(string: "\(page)", attributes: [
                .font: serif(9, weight: .regular),
                .foregroundColor: NSColor(white: 0.45, alpha: 1),
            ])
            let line = CTLineCreateWithAttributedString(number)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = CGPoint(x: (pageSize.width - width) / 2, y: margin / 2)
            CTLineDraw(line, context)
            context.endPDFPage()

            start = range.location + range.length
            page += 1
        }
        context.closePDF()
        return data as Data
    }

    private static func attributedText(for script: Script) -> (NSAttributedString, [NSRange]) {
        let ink = NSColor(white: 0.1, alpha: 1)
        let quiet = NSColor(white: 0.42, alpha: 1)
        func paragraph(lineHeight: CGFloat, before: CGFloat, after: CGFloat, alignment: NSTextAlignment = .natural) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = lineHeight
            style.maximumLineHeight = lineHeight
            style.paragraphSpacingBefore = before
            style.paragraphSpacing = after
            style.alignment = alignment
            return style
        }
        let bodyStyle = paragraph(lineHeight: 18, before: 0, after: 9)
        let body: [NSAttributedString.Key: Any] = [.font: serif(12, weight: .regular), .foregroundColor: ink, .paragraphStyle: bodyStyle]

        let text = NSMutableAttributedString()
        var headings: [NSRange] = []
        text.append(NSAttributedString(string: script.title + "\n", attributes: [
            .font: serif(22, weight: .semibold), .foregroundColor: ink, .paragraphStyle: paragraph(lineHeight: 28, before: 0, after: 22),
        ]))
        for block in blocks(of: script.body) {
            switch block {
            case .heading(let title):
                let start = text.length
                text.append(NSAttributedString(string: title + "\n", attributes: [
                    .font: serif(14, weight: .semibold), .foregroundColor: ink, .paragraphStyle: paragraph(lineHeight: 19, before: 14, after: 5),
                ]))
                headings.append(NSRange(location: start, length: text.length - start))
            case .cardBreak:
                text.append(NSAttributedString(string: "·  ·  ·\n", attributes: [
                    .font: serif(12, weight: .regular), .foregroundColor: quiet, .paragraphStyle: paragraph(lineHeight: 18, before: 6, after: 12, alignment: .center),
                ]))
            case .paragraph(let lines):
                for (index, line) in lines.enumerated() {
                    for span in line {
                        var attributes = body
                        switch span.kind {
                        case .plain: break
                        case .emphasis: attributes[.font] = serif(12, weight: .semibold)
                        case .cue:
                            attributes[.font] = NSFontManager.shared.convert(serif(11.5, weight: .regular), toHaveTrait: .italicFontMask)
                            attributes[.foregroundColor] = quiet
                        }
                        text.append(NSAttributedString(string: span.text, attributes: attributes))
                    }
                    text.append(NSAttributedString(string: index == lines.count - 1 ? "\n" : "\u{2028}", attributes: body))
                }
            }
        }
        return (text, headings)
    }

    private static func serif(_ size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    // MARK: Reading the body

    enum Block: Equatable {
        case heading(String)
        /// Lines of one paragraph. A list item is a line of its own.
        case paragraph([[Span]])
        case cardBreak
    }

    struct Span: Equatable {
        enum Kind: Equatable { case plain, emphasis, cue }
        var text: String
        var kind: Kind
    }

    /// The body as the prompter reads it: comments gone, headings and `---` separate, list markers kept as bullets.
    static func blocks(of body: String) -> [Block] {
        var blocks: [Block] = []
        var lines: [[Span]] = []
        func closeParagraph() {
            if !lines.isEmpty { blocks.append(.paragraph(lines)) }
            lines = []
        }
        let text = body.replacingOccurrences(of: #"<!--[\s\S]*?(-->|$)"#, with: "", options: .regularExpression)
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                closeParagraph()
            } else if line.count >= 3, line.allSatisfy({ $0 == "-" }) {
                closeParagraph()
                blocks.append(.cardBreak)
            } else if line.hasPrefix("#") {
                closeParagraph()
                let title = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { blocks.append(.heading(title)) }
            } else if let marker = line.range(of: #"^([-*•]|\d+\.)\s+"#, options: .regularExpression) {
                lines.append([Span(text: "• ", kind: .plain)] + spans(String(line[marker.upperBound...])))
            } else {
                // Lines of one paragraph run together, as they do on the prompter.
                if var last = lines.popLast() {
                    last.append(Span(text: " ", kind: .plain))
                    lines.append(last + spans(line))
                } else {
                    lines.append(spans(line))
                }
            }
        }
        closeParagraph()
        if blocks.first == .cardBreak { blocks.removeFirst() }
        return blocks
    }

    /// Splits a line into plain text, `*emphasis*` without its marks, and `[cues]` with their brackets.
    static func spans(_ line: String) -> [Span] {
        var spans: [Span] = []
        var current = ""
        var kind = Span.Kind.plain
        func flush() {
            if !current.isEmpty { spans.append(Span(text: current, kind: kind)) }
            current = ""
        }
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if kind != .cue, character == "[" {
                flush()
                kind = .cue
                current.append(character)
            } else if kind == .cue, character == "]" {
                current.append(character)
                flush()
                kind = .plain
            } else if kind != .cue, character == "*" || character == "_", isMarker(at: index, in: line) {
                while index < line.endIndex, line[index] == character { index = line.index(after: index) }
                flush()
                kind = kind == .emphasis ? .plain : .emphasis
                continue
            } else {
                current.append(character)
            }
            index = line.index(after: index)
        }
        flush()
        return spans.map { $0.kind == .emphasis && !$0.text.contains(where: \.isLetter) ? Span(text: $0.text, kind: .plain) : $0 }
    }

    /// `*` and `_` mark emphasis at the edge of a word, not inside one, as in snake_case or 5*3.
    private static func isMarker(at index: String.Index, in line: String) -> Bool {
        let before = index > line.startIndex ? line[line.index(before: index)] : " "
        var after = index
        while after < line.endIndex, line[after] == line[index] { after = line.index(after: after) }
        let next = after < line.endIndex ? line[after] : " "
        let opens = (before.isWhitespace || before.isPunctuation) && !next.isWhitespace
        let closes = !before.isWhitespace && (next.isWhitespace || next.isPunctuation)
        return opens || closes
    }
}
