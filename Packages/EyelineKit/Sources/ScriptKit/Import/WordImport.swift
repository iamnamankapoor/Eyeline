import Foundation

/// Word documents (.docx), read from their XML. AppKit's reader drops formatting that comes from styles, and Word
/// marks headings with styles, so this reads the styles itself: a paragraph style with an outline level is a
/// heading, the Title style is the script's title, and bold and italic come from runs and their styles.
enum WordImport {
    static func paragraphs(in archive: ZipArchive) throws(DocumentImportError) -> [RichTextImport.Paragraph] {
        guard let document = try xml(archive, "word/document.xml") else { throw .damaged }
        let styles = Styles(try xml(archive, "word/styles.xml"))
        guard let body = document.descendants(named: "body").first else { throw .damaged }
        return body.descendants(named: "p").map { paragraph(from: $0, styles: styles) }
    }

    private static func xml(_ archive: ZipArchive, _ path: String) throws(DocumentImportError) -> XMLNode? {
        let data: Data?
        do { data = try archive.contents(of: path) } catch { throw DocumentImportError(error) }
        guard let data else { return nil }
        guard let node = XMLNode.parse(data) else { throw .damaged }
        return node
    }

    private static func paragraph(from node: XMLNode, styles: Styles) -> RichTextImport.Paragraph {
        let properties = node.children.first { $0.name == "pPr" }
        let styleID = properties?.children.first { $0.name == "pStyle" }?.value
        let style = styleID.flatMap { styles.paragraph[$0] }
        let paragraphFormat = style?.format ?? Format()
        var runs: [RichTextImport.Paragraph.Run] = []

        func walk(_ node: XMLNode) {
            switch node.name {
            // Deleted text in tracked changes, field codes, and text boxes (read as paragraphs of their own).
            case "del", "instrText", "delText", "txbxContent", "pPr", "rPr": return
            case "r":
                let runProperties = node.children.first { $0.name == "rPr" }
                let characterStyle = runProperties?.children.first { $0.name == "rStyle" }?.value.flatMap { styles.character[$0] }
                let format = styles.defaults
                    .overlaid(by: paragraphFormat)
                    .overlaid(by: characterStyle ?? Format())
                    .overlaid(by: runProperties.map(Format.init(runProperties:)) ?? Format())
                var text = ""
                for child in node.children {
                    switch child.name {
                    case "t": text += child.text
                    case "tab": text += " "
                    case "br", "cr": text += child.attribute(endingWith: ":type") == "page" ? "" : "\u{2028}"
                    case "noBreakHyphen": text += "-"
                    default: break
                    }
                }
                if !text.isEmpty {
                    runs.append(.init(text: text, bold: format.bold ?? false, italic: format.italic ?? false, size: format.size ?? 11))
                }
            default:
                node.children.forEach(walk)
            }
        }
        node.children.forEach(walk)

        let isList = properties?.children.contains { $0.name == "numPr" } == true || style?.isList == true
        var result = RichTextImport.Paragraph(runs: runs, headerLevel: style?.headingLevel ?? 0, isListItem: isList)
        result.isTitle = style?.isTitle ?? false
        return result
    }

    /// Bold, italic and size, each unset unless the XML says so, so layers can be stacked.
    struct Format {
        var bold: Bool?
        var italic: Bool?
        var size: CGFloat?

        init(bold: Bool? = nil, italic: Bool? = nil, size: CGFloat? = nil) {
            self.bold = bold
            self.italic = italic
            self.size = size
        }

        /// From `w:rPr`, or from an element that holds one.
        init(runProperties node: XMLNode) {
            let properties = node.name == "rPr" ? node : node.children.first { $0.name == "rPr" }
            guard let properties else { return }
            for child in properties.children {
                switch child.name {
                case "b": bold = child.isOn
                case "i": italic = child.isOn
                case "sz": size = child.value.flatMap(Double.init).map { CGFloat($0) / 2 }
                default: break
                }
            }
        }

        func overlaid(by other: Format) -> Format {
            Format(bold: other.bold ?? bold, italic: other.italic ?? italic, size: other.size ?? size)
        }
    }

    /// The document's styles, with `basedOn` chains resolved.
    struct Styles {
        struct ParagraphStyle {
            var format: Format
            var headingLevel: Int
            var isTitle: Bool
            var isList: Bool
        }

        var paragraph: [String: ParagraphStyle] = [:]
        var character: [String: Format] = [:]
        var defaults = Format()

        init(_ root: XMLNode?) {
            guard let root else { return }
            if let runDefaults = root.descendants(named: "rPrDefault").first {
                defaults = Format(runProperties: runDefaults)
            }
            var nodes: [String: XMLNode] = [:]
            for style in root.descendants(named: "style") {
                if let id = style.attribute(endingWith: ":styleId") { nodes[id] = style }
            }
            func chain(_ id: String) -> [XMLNode] {
                var result: [XMLNode] = []
                var next: String? = id
                while let current = next, let node = nodes[current], result.count < 20 {
                    result.insert(node, at: 0)
                    next = node.children.first { $0.name == "basedOn" }?.value
                }
                return result
            }
            for (id, node) in nodes {
                let lineage = chain(id)
                let format = lineage.reduce(Format()) { $0.overlaid(by: Format(runProperties: $1)) }
                switch node.attribute(endingWith: ":type") {
                case "character":
                    character[id] = format
                case "paragraph", nil:
                    let name = (node.children.first { $0.name == "name" }?.value ?? id).lowercased()
                    let outline = lineage.compactMap { $0.descendants(named: "outlineLvl").first?.value.flatMap(Int.init) }.last
                    var level = outline.map { $0 + 1 } ?? 0
                    if level == 0, name.hasPrefix("heading "), let number = Int(name.dropFirst(8)) { level = number }
                    let isTitle = name == "title"
                    paragraph[id] = ParagraphStyle(format: format, headingLevel: isTitle ? 1 : min(level, 9), isTitle: isTitle, isList: name.hasPrefix("list"))
                default:
                    break
                }
            }
        }
    }
}

private extension XMLNode {
    /// `w:val`, whatever the prefix.
    var value: String? { attribute(endingWith: ":val") ?? attributes["val"] }

    /// A toggle such as `<w:b/>` is on unless its value says off.
    var isOn: Bool {
        guard let value else { return true }
        return !["0", "false", "off", "none"].contains(value.lowercased())
    }
}
