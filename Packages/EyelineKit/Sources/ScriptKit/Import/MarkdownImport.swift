import Foundation

/// Text and Markdown files from other apps, brought into the subset Eyeline reads: links become their words,
/// images and HTML tags go, `===` underlines become headings, and other separators become `---`.
enum MarkdownImport {
    static func normalize(_ text: String) -> (title: String?, body: String, layout: ScriptLayout) {
        var text = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        var title: String?
        var layout = ScriptLayout.scroll
        if let frontMatter = frontMatter(in: text) {
            title = frontMatter.title
            layout = frontMatter.layout
            text = frontMatter.rest
        }

        var lines: [String] = []
        var inFence = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if !inFence {
                // A `===` underline turns the line above into a heading. A `---` underline is left alone: in
                // Eyeline it starts a new card.
                if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "=" }), let previous = lines.last, !previous.trimmingCharacters(in: .whitespaces).isEmpty {
                    lines[lines.count - 1] = "# " + previous.trimmingCharacters(in: .whitespaces)
                    continue
                }
                if isThematicBreak(trimmed) {
                    lines.append("---")
                    continue
                }
                if trimmed.range(of: #"^\[[^\]]+\]:\s*\S+"#, options: .regularExpression) != nil { continue }
                while let quote = line.range(of: #"^\s*>\s?"#, options: .regularExpression) { line.removeSubrange(quote) }
                line = inline(line)
            }
            lines.append(line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression))
        }

        var body = lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title == nil, let lifted = liftTitle(from: body) {
            title = lifted.title
            body = lifted.body
        }
        return (title, body, layout)
    }

    /// A document that opens with a heading followed straight away by another heading: the first is its title,
    /// and the headings under it move up a level.
    static func liftTitle(from body: String) -> (title: String, body: String)? {
        var blocks = body.components(separatedBy: "\n\n")
        guard blocks.count >= 2, let first = heading(blocks[0]), heading(blocks[1]) != nil else { return nil }
        blocks.removeFirst()
        return (first, promoteHeadings(blocks.joined(separator: "\n\n")))
    }

    /// Moves every heading up so the top level is `#`.
    static func promoteHeadings(_ body: String) -> String {
        let blocks = body.components(separatedBy: "\n\n")
        let levels = blocks.filter { heading($0) != nil }.map { $0.prefix { $0 == "#" }.count }
        guard let top = levels.min(), top > 1 else { return body }
        return blocks.map { heading($0) != nil ? String($0.dropFirst(top - 1)) : $0 }.joined(separator: "\n\n")
    }

    private static func heading(_ block: String) -> String? {
        guard !block.contains("\n"), block.hasPrefix("#") else { return nil }
        let text = block.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private static func isThematicBreak(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let mark = marks.first, "*_-".contains(mark) else { return false }
        return marks.allSatisfy { $0 == mark } && (mark != "-" || line.contains(" "))
    }

    private static func inline(_ line: String) -> String {
        line
            .replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\[[^\]]*\]"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"<(https?://[^>\s]+)>"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"<br\s*/?>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"</?[A-Za-z][^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "`", with: "")
    }

    /// YAML front matter: `---`, then only `key: value` lines (or their indented continuations), then `---`.
    /// An Eyeline file's own `layout:` is kept.
    private static func frontMatter(in text: String) -> (title: String?, layout: ScriptLayout, rest: String)? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        var title: String?
        var layout = ScriptLayout.scroll
        for (index, line) in lines.enumerated().dropFirst().prefix(80) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                guard index > 1 else { return nil }
                return (title, layout, lines[(index + 1)...].joined(separator: "\n"))
            }
            if trimmed.isEmpty || line.first?.isWhitespace == true || trimmed.hasPrefix("- ") { continue }
            guard let colon = trimmed.firstIndex(of: ":"),
                  trimmed[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
            switch trimmed[..<colon].lowercased() {
            case "title": if !value.isEmpty { title = value }
            case "layout": layout = ScriptLayout(rawValue: value) ?? .scroll
            default: break
            }
        }
        return nil
    }
}
