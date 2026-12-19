import AppKit
import PDFKit

/// Text from a PDF, reflowed: hard-wrapped lines are joined into paragraphs, and page numbers and the header or
/// footer repeated on every page are dropped.
enum PDFImport {
    struct Line: Equatable {
        var text: String
        /// Distance from the top of the page to the top of the line.
        var top: CGFloat
        var left: CGFloat
        var right: CGFloat
        var size: CGFloat
    }

    static func markdown(from url: URL) throws(DocumentImportError) -> (title: String?, body: String, notes: [String]) {
        guard let document = PDFDocument(url: url) else { throw .damaged }
        if document.isLocked { throw .locked }
        let pages = lines(of: document)
        guard pages.contains(where: { !$0.isEmpty }) else { throw .scannedPDF }
        let result = reflow(pages)
        let notes = result.droppedRepeats ? ["The header or footer repeated on each page was left out."] : []
        if let lifted = MarkdownImport.liftTitle(from: result.body) { return (lifted.title, lifted.body, notes) }
        return (nil, result.body, notes)
    }

    static func lines(of document: PDFDocument) -> [[Line]] {
        (0..<document.pageCount).map { index in
            guard let page = document.page(at: index) else { return [] }
            let box = page.bounds(for: .cropBox)
            guard let selection = page.selection(for: box) else { return [] }
            return selection.selectionsByLine().compactMap { line in
                guard let text = line.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
                let bounds = line.bounds(for: page)
                let font = line.attributedString.flatMap { $0.length > 0 ? $0.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil }
                return Line(text: text, top: box.maxY - bounds.maxY, left: bounds.minX, right: bounds.maxX, size: font?.pointSize ?? bounds.height)
            }
        }
    }

    // MARK: Reflow

    static func reflow(_ pages: [[Line]]) -> (body: String, droppedRepeats: Bool) {
        let (pages, droppedRepeats) = withoutPageFurniture(pages)
        let body = pages.flatMap { $0 }
        guard !body.isEmpty else { return ("", droppedRepeats) }

        var sizes: [CGFloat: Int] = [:]
        for line in body { sizes[line.size.rounded(), default: 0] += line.text.count }
        let bodySize = sizes.max { $0.value < $1.value }?.key ?? 12
        let bodyLines = body.filter { abs($0.size.rounded() - bodySize) <= 0.5 }
        let leftEdge = percentile(bodyLines.map(\.left), 0.1) ?? 0
        let rightEdge = percentile(bodyLines.map(\.right), 0.9) ?? 0
        let width = max(rightEdge - leftEdge, 1)
        var gaps: [CGFloat] = []
        for page in pages {
            for (line, next) in zip(page, page.dropFirst()) where abs(line.size.rounded() - bodySize) <= 0.5 && abs(next.size.rounded() - bodySize) <= 0.5 {
                let gap = next.top - line.top
                if gap > 0 { gaps.append(gap) }
            }
        }
        let lineGap = percentile(gaps, 0.5) ?? bodySize * 1.3
        let headingSizes = Set(body.map { $0.size.rounded() }.filter { $0 >= bodySize * 1.15 }).sorted(by: >)

        enum Block {
            case heading(level: Int, text: String, size: CGFloat)
            case paragraph(String)
        }
        var blocks: [Block] = []
        var previous: (line: Line, page: Int)?

        for (pageIndex, page) in pages.enumerated() {
            for line in page {
                defer { previous = (line, pageIndex) }
                let words = line.text.split(whereSeparator: \.isWhitespace)
                let isHeading = line.size.rounded() >= bodySize * 1.15 && words.count <= 15 && line.text.last != "."
                let gap = previous.map { $0.page == pageIndex ? line.top - $0.line.top : 0 } ?? .infinity
                let closeBelow = gap <= lineGap * 1.45

                if isHeading {
                    let level = min((headingSizes.firstIndex(of: line.size.rounded()) ?? 0) + 1, 3)
                    if case .heading(let lastLevel, let text, let size) = blocks.last, lastLevel == level, abs(size - line.size) < 0.5, closeBelow {
                        blocks[blocks.count - 1] = .heading(level: level, text: text + " " + line.text, size: size)
                    } else {
                        blocks.append(.heading(level: level, text: line.text, size: line.size))
                    }
                    continue
                }

                if let bullet = line.text.range(of: #"^[•◦▪●■–\-]\s+"#, options: .regularExpression) {
                    blocks.append(.paragraph(String(line.text[bullet.upperBound...])))
                    continue
                }

                if case .paragraph(let text) = blocks.last, let previous {
                    let ended = text.last.map { ".!?:”\"’)".contains($0) } ?? false
                    let short = previous.line.right < rightEdge - width * 0.15
                    let indented = line.left > leftEdge + line.size
                    let sameFlow = previous.page == pageIndex ? closeBelow : true
                    if sameFlow && !(ended && (short || indented)) {
                        blocks[blocks.count - 1] = .paragraph(join(text, line.text))
                        continue
                    }
                }
                blocks.append(.paragraph(line.text))
            }
        }

        let markdown = blocks.map { block in
            switch block {
            case .heading(let level, let text, _): String(repeating: "#", count: level) + " " + text
            case .paragraph(let text): text
            }
        }
        return (markdown.joined(separator: "\n\n"), droppedRepeats)
    }

    /// A word broken across lines with a hyphen is joined back together.
    private static func join(_ text: String, _ next: String) -> String {
        if text.hasSuffix("-"), text.dropLast().last?.isLetter == true, next.first?.isLowercase == true {
            return String(text.dropLast()) + next
        }
        return text + " " + next
    }

    /// Drops page numbers, and lines repeated at the top or bottom of most pages (running headers and footers).
    private static func withoutPageFurniture(_ pages: [[Line]]) -> ([[Line]], Bool) {
        func edges(_ page: [Line]) -> Set<Int> {
            Set(page.indices.prefix(2)).union(page.indices.suffix(2))
        }
        func key(_ text: String) -> String {
            text.lowercased().replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var counts: [String: Int] = [:]
        for page in pages {
            for key in Set(edges(page).map { key(page[$0].text) }) { counts[key, default: 0] += 1 }
        }
        let repeated = pages.count >= 2 ? Set(counts.filter { $0.value >= max(2, (pages.count + 1) / 2) }.keys) : []
        var dropped = false
        let cleaned = pages.map { page in
            let edge = edges(page)
            return page.enumerated().compactMap { index, line -> Line? in
                guard edge.contains(index) else { return line }
                if line.text.range(of: #"^[-–\s]*(page\s+)?\d{1,4}(\s*(of|/)\s*\d{1,4})?[-–\s]*$"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
                if repeated.contains(key(line.text)) {
                    dropped = true
                    return nil
                }
                return line
            }
        }
        return (cleaned, dropped)
    }

    private static func percentile(_ values: [CGFloat], _ fraction: Double) -> CGFloat? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[min(Int(Double(sorted.count - 1) * fraction), sorted.count - 1)]
    }
}
