import Foundation

/// Changes to one section of a script's Markdown, leaving the rest exactly as written.
public enum SectionEditing {
    /// The Markdown with the text under section `index` replaced by `newBody`. The heading or `---` line that opens the
    /// section stays; a first line in `newBody` that repeats the heading is dropped. The blank lines around the old text
    /// stay as they were, so replacing a section with its own text changes nothing. Nil when there is no such section.
    public static func replacingBody(ofSection index: Int, in markdown: String, with newBody: String) -> String? {
        let parsed = ScriptParser.parse(markdown)
        guard parsed.sections.indices.contains(index) else { return nil }
        let text = markdown as NSString
        let start = parsed.sections[index].sourceOffset
        let isLast = index + 1 == parsed.sections.count
        let end = isLast ? text.length : parsed.sections[index + 1].sourceOffset

        let openingLine = text.lineRange(for: NSRange(location: min(start, text.length), length: 0))
        let firstLine = text.substring(with: openingLine).trimmingCharacters(in: .whitespacesAndNewlines)
        let opensWithLine = firstLine.hasPrefix("#") || (firstLine.count >= 3 && firstLine.allSatisfy { $0 == "-" })
        let bodyStart = opensWithLine ? min(NSMaxRange(openingLine), end) : start

        var body = newBody.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let heading = parsed.sections[index].title, !heading.isEmpty {
            let lines = body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            if let first = lines.first, first.hasPrefix("#"),
               first.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(heading) == .orderedSame {
                body = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
        }

        let old = NSRange(location: bodyStart, length: end - bodyStart)
        let oldText = text.substring(with: old)
        let core = oldText.trimmingCharacters(in: .whitespacesAndNewlines)
        var replacement: String
        if !core.isEmpty, !body.isEmpty, let found = oldText.range(of: core) {
            replacement = String(oldText[..<found.lowerBound]) + body + String(oldText[found.upperBound...])
        } else {
            // No old text to take the spacing from, or none to put in: a blank line after the heading and before the next.
            replacement = body
            if opensWithLine, !body.isEmpty { replacement = "\n" + replacement }
            if !isLast { replacement += body.isEmpty && opensWithLine ? "\n" : "\n\n" }
        }
        return text.replacingCharacters(in: old, with: replacement)
    }

    public enum HeadingMatch: Sendable, Equatable {
        case found(Int)
        /// Several sections match equally well, counted from zero.
        case ambiguous([Int])
        case none
    }

    public static func section(headed heading: String, in parsed: ParsedScript) -> HeadingMatch {
        section(headed: heading, among: parsed.sections.map(\.title))
    }

    /// The section a person names by its heading or part of it, comparing words and ignoring case and punctuation.
    /// An exact heading wins; then a heading that starts with the words; then one that contains them all, in any
    /// order. The first of these that any heading meets decides: one match is found, several are a tie.
    public static func section(headed heading: String, among headings: [String?]) -> HeadingMatch {
        let wanted = words(of: heading)
        guard !wanted.isEmpty else { return .none }
        let candidates = headings.map { words(of: $0 ?? "") }
        let levels: [([String]) -> Bool] = [
            { $0 == wanted },
            { $0.starts(with: wanted) },
            { Set(wanted).isSubset(of: $0) },
        ]
        for matches in levels {
            let found = candidates.indices.filter { matches(candidates[$0]) }
            if found.count == 1 { return .found(found[0]) }
            if found.count > 1 { return .ambiguous(found) }
        }
        return .none
    }

    private static func words(of text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}

extension UUID {
    /// The same identifier for the same name, for files that do not carry an id of their own, so a script can be
    /// found again by id before Eyeline first saves it. Two 64-bit FNV-1a hashes, with the UUID version bits set to 8.
    public init(stableName name: String) {
        func fnv(_ seed: UInt64) -> UInt64 {
            name.utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        }
        let high = fnv(0xcbf29ce484222325)
        let low = fnv(0x84222325cbf29ce4)
        var bytes = (0..<8).map { UInt8(truncatingIfNeeded: high >> (56 - $0 * 8)) } + (0..<8).map { UInt8(truncatingIfNeeded: low >> (56 - $0 * 8)) }
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        self = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
