import Foundation

/// Speaker notes from a PowerPoint file (.pptx): one card per slide that has notes, in the order the slides are shown.
enum PresentationImport {
    struct Slide: Equatable {
        var title: String?
        var notes: [String]
        var isHidden: Bool
    }

    static func slides(in archive: ZipArchive) throws(DocumentImportError) -> [Slide] {
        let presentation = try xml(archive, "ppt/presentation.xml")
        let relations = try relationships(archive, for: "ppt/presentation.xml")
        // The order of sldId elements is the order of the slides, whatever the slide files are called.
        let order = presentation.descendants(named: "sldId").compactMap { $0.attribute(endingWith: ":id") }
        var slides: [Slide] = []
        for id in order {
            guard let path = relations[id]?.target else { continue }
            let slide = try xml(archive, path)
            let notesPath = try relationships(archive, for: path).values.first { $0.type.hasSuffix("/notesSlide") }?.target
            let notes = try notesPath.map { path throws(DocumentImportError) in try xml(archive, path) }
            slides.append(Slide(
                title: placeholders(in: slide, types: ["title", "ctrTitle"]).first.map { $0.joined(separator: " ") }.flatMap(nonEmpty),
                notes: notes.map { placeholders(in: $0, types: ["body"]).flatMap { $0 } } ?? [],
                isHidden: slide.attributes["show"] == "0"
            ))
        }
        return slides
    }

    /// Markdown with one section per slide that has notes, and what was left out.
    static func script(from slides: [Slide]) -> (body: String, notes: [String]) {
        var sections: [String] = []
        var withoutNotes = 0
        var hidden = 0
        for (index, slide) in slides.enumerated() {
            if slide.isHidden {
                hidden += 1
                continue
            }
            guard !slide.notes.isEmpty else {
                withoutNotes += 1
                continue
            }
            let title = slide.title.map(oneLine) ?? "Slide \(index + 1)"
            sections.append("# \(title)\n\n" + slide.notes.joined(separator: "\n\n"))
        }
        var notes: [String] = []
        if withoutNotes > 0 { notes.append(withoutNotes == 1 ? "1 slide had no notes and was skipped." : "\(withoutNotes) slides had no notes and were skipped.") }
        if hidden > 0 { notes.append(hidden == 1 ? "1 hidden slide was skipped." : "\(hidden) hidden slides were skipped.") }
        return (sections.joined(separator: "\n\n"), notes)
    }

    // MARK: Parts of the package

    private struct Relationship {
        var target: String
        var type: String
    }

    private static func xml(_ archive: ZipArchive, _ path: String) throws(DocumentImportError) -> XMLNode {
        let data: Data?
        do { data = try archive.contents(of: path) } catch { throw DocumentImportError(error) }
        guard let data, let node = XMLNode.parse(data) else { throw .damaged }
        return node
    }

    /// Relationship id to the part it points at, resolved to a path inside the archive.
    private static func relationships(_ archive: ZipArchive, for part: String) throws(DocumentImportError) -> [String: Relationship] {
        let folder = (part as NSString).deletingLastPathComponent
        let file = (part as NSString).lastPathComponent
        let path = folder + "/_rels/" + file + ".rels"
        guard archive.names.contains(path) else { return [:] }
        var result: [String: Relationship] = [:]
        for relation in try xml(archive, path).descendants(named: "Relationship") {
            guard let id = relation.attributes["Id"], let target = relation.attributes["Target"], relation.attributes["TargetMode"] != "External" else { continue }
            result[id] = Relationship(target: resolve(target, from: folder), type: relation.attributes["Type"] ?? "")
        }
        return result
    }

    private static func resolve(_ target: String, from folder: String) -> String {
        var parts = target.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
        for part in target.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    /// The paragraphs of each shape whose placeholder is one of `types`.
    private static func placeholders(in root: XMLNode, types: Set<String>) -> [[String]] {
        root.descendants(named: "sp").compactMap { shape in
            guard let placeholder = shape.descendants(named: "ph").first,
                  types.contains(placeholder.attributes["type"] ?? "body") else { return nil }
            let paragraphs = shape.descendants(named: "p").compactMap { paragraph in nonEmpty(text(of: paragraph)) }
            return paragraphs.isEmpty ? nil : paragraphs
        }
    }

    private static func text(of paragraph: XMLNode) -> String {
        var result = ""
        func walk(_ node: XMLNode) {
            switch node.name {
            case "t": result += node.text
            case "br": result += "\n"
            case "tab": result += " "
            default: node.children.forEach(walk)
            }
        }
        walk(paragraph)
        return result
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }
}

/// A small XML tree, enough to walk Office documents. Element names drop their namespace prefix.
final class XMLNode {
    let name: String
    let attributes: [String: String]
    fileprivate(set) var children: [XMLNode] = []
    fileprivate(set) var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    static func parse(_ data: Data) -> XMLNode? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldResolveExternalEntities = false
        return parser.parse() ? builder.root : nil
    }

    func descendants(named name: String) -> [XMLNode] {
        var found: [XMLNode] = []
        func walk(_ node: XMLNode) {
            for child in node.children {
                if child.name == name { found.append(child) }
                walk(child)
            }
        }
        walk(self)
        return found
    }

    func attribute(endingWith suffix: String) -> String? {
        attributes.first { $0.key.hasSuffix(suffix) }?.value
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLNode?
        private var stack: [XMLNode] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            let node = XMLNode(name: local, attributes: attributes)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }
    }
}
