import AppKit
import Foundation
import UniformTypeIdentifiers

/// A document turned into a script, before it is saved to the library.
public struct ImportedDocument: Sendable, Equatable {
    public var title: String
    /// Markdown, as the editor and the prompter read it.
    public var body: String
    public var layout: ScriptLayout
    /// What did not come across, in a sentence each, such as "3 slides had no notes and were skipped."
    public var notes: [String]

    public init(title: String, body: String, layout: ScriptLayout = .scroll, notes: [String] = []) {
        self.title = title
        self.body = body
        self.layout = layout
        self.notes = notes
    }
}

/// Why a document could not be imported, in words for the person who chose it.
public enum DocumentImportError: Error, Equatable, Sendable, LocalizedError {
    case keynote
    case pages
    case unsupported(String)
    case empty
    case noSpeakerNotes(slides: Int)
    case scannedPDF
    case locked
    case damaged
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .keynote: "Eyeline can’t read Keynote files. In Keynote, choose File > Export To > PowerPoint, then import the .pptx file."
        case .pages: "Eyeline can’t read Pages files. In Pages, choose File > Export To > Word, then import the .docx file."
        case .unsupported(let ext): "Eyeline can’t import \(ext.isEmpty ? "this kind of file" : ".\(ext) files"). It reads text, Markdown, RTF, Word, PDF and PowerPoint files."
        case .empty: "There is no text in this file."
        case .noSpeakerNotes(let slides): "None of the \(slides) slides has speaker notes, so there is nothing to read."
        case .scannedPDF: "This PDF has no text that Eyeline can read. It may be a scanned image."
        case .locked: "This PDF is locked with a password. Open it in Preview, remove the password, then import it again."
        case .damaged: "This file seems to be damaged, so Eyeline could not read it."
        case .unreadable(let reason): "Eyeline could not read this file. \(reason)"
        }
    }

    init(_ zip: ZipArchive.Failure) {
        switch zip {
        case .notAZip, .damaged: self = .damaged
        case .unsupported: self = .unreadable("It uses a kind of compression Eyeline does not support.")
        case .tooLarge: self = .unreadable("It is too large.")
        }
    }
}

public enum DocumentImporter {
    /// The kinds of file the import panel offers. Keynote is left out on purpose: there is no public way to read
    /// its speaker notes, so the panel says how to export to PowerPoint instead.
    public static let contentTypes: [UTType] = [.plainText, .rtf, .rtfd, .pdf] + [
        "net.daringfireball.markdown", "com.microsoft.word.doc", "org.openxmlformats.wordprocessingml.document",
        "org.oasis-open.opendocument.text", "org.openxmlformats.presentationml.presentation",
    ].compactMap { UTType($0) } + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }

    /// One sentence for the top of the import panel.
    public static let panelMessage = "Choose a text, Markdown, RTF, Word, PDF or PowerPoint file. For a Keynote deck, first choose File > Export To > PowerPoint in Keynote."

    public static func importDocument(at url: URL) throws(DocumentImportError) -> ImportedDocument {
        let fileTitle = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        var document: ImportedDocument
        switch ext {
        case "txt", "text", "md", "markdown", "mdown", "mkd":
            let text = try readText(url)
            let markdown = MarkdownImport.normalize(text)
            document = ImportedDocument(title: markdown.title ?? fileTitle, body: markdown.body, layout: markdown.layout)
        case "docx":
            let rich = RichTextImport.markdown(from: try WordImport.paragraphs(in: try readArchive(url)))
            document = ImportedDocument(title: rich.title ?? fileTitle, body: rich.body)
        case "rtf", "rtfd", "doc", "odt":
            let rich = RichTextImport.markdown(from: try readAttributed(url, ext: ext))
            document = ImportedDocument(title: rich.title ?? fileTitle, body: rich.body)
        case "pdf":
            let pdf = try PDFImport.markdown(from: url)
            document = ImportedDocument(title: pdf.title ?? fileTitle, body: pdf.body, notes: pdf.notes)
        case "pptx":
            let slides = try PresentationImport.slides(in: try readArchive(url))
            let script = PresentationImport.script(from: slides)
            guard !script.body.isEmpty else { throw slides.isEmpty ? .empty : .noSpeakerNotes(slides: slides.count) }
            document = ImportedDocument(title: fileTitle, body: script.body, layout: .cards, notes: script.notes)
        case "key": throw .keynote
        case "pages": throw .pages
        default: throw .unsupported(ext)
        }
        document.title = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if document.title.isEmpty { document.title = fileTitle }
        guard !document.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .empty }
        return document
    }

    private static func readData(_ url: URL) throws(DocumentImportError) -> Data {
        do { return try Data(contentsOf: url) } catch { throw .unreadable(error.localizedDescription) }
    }

    private static func readArchive(_ url: URL) throws(DocumentImportError) -> ZipArchive {
        let data = try readData(url)
        do { return try ZipArchive(data) } catch { throw DocumentImportError(error) }
    }

    /// UTF-8 first, then whatever encoding Foundation can detect, so old Windows text files still read.
    private static func readText(_ url: URL) throws(DocumentImportError) -> String {
        let data = try readData(url)
        if let text = String(data: data, encoding: .utf8) { return text }
        var encoding = String.Encoding.utf8
        if let text = try? String(contentsOf: url, usedEncoding: &encoding) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        throw .unreadable("The text is not in an encoding Eyeline recognizes.")
    }

    private static func readAttributed(_ url: URL, ext: String) throws(DocumentImportError) -> NSAttributedString {
        let type: NSAttributedString.DocumentType = switch ext {
        case "rtfd": .rtfd
        case "doc": .docFormat
        case "odt": .openDocument
        default: .rtf
        }
        do {
            return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
        } catch {
            throw .damaged
        }
    }
}
