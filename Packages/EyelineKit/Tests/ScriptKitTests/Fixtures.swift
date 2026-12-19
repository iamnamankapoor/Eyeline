import AppKit
import Compression
import CoreText
import Foundation
@testable import ScriptKit

/// Builds the documents the import tests read: zip archives, PowerPoint decks, Word files and PDFs.
enum Fixtures {
    static func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "eyeline-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func write(_ data: Data, named name: String) throws -> URL {
        let url = folder().appending(path: name)
        try data.write(to: url)
        return url
    }

    // MARK: Zip

    struct ZipEntry {
        var name: String
        var data: Data
        var deflate = true
        /// Overrides for building broken archives.
        var method: UInt16?
        var crc: UInt32?
        var declaredSize: UInt32?
    }

    static func zip(_ entries: [ZipEntry]) -> Data {
        var archive = Data()
        var directory = Data()
        for entry in entries {
            let stored = entry.deflate ? deflate(entry.data) : entry.data
            let method = entry.method ?? (entry.deflate ? 8 : 0)
            let crc = entry.crc ?? CRC32.checksum(entry.data)
            let size = entry.declaredSize ?? UInt32(entry.data.count)
            let name = Data(entry.name.utf8)
            let offset = UInt32(archive.count)

            archive.append(le32(0x0403_4B50)); archive.append(le16(20)); archive.append(le16(0)); archive.append(le16(method))
            archive.append(le16(0)); archive.append(le16(0)); archive.append(le32(crc))
            archive.append(le32(UInt32(stored.count))); archive.append(le32(size))
            archive.append(le16(UInt16(name.count))); archive.append(le16(0)); archive.append(name); archive.append(stored)

            directory.append(le32(0x0201_4B50)); directory.append(le16(20)); directory.append(le16(20)); directory.append(le16(0)); directory.append(le16(method))
            directory.append(le16(0)); directory.append(le16(0)); directory.append(le32(crc))
            directory.append(le32(UInt32(stored.count))); directory.append(le32(size))
            directory.append(le16(UInt16(name.count))); directory.append(le16(0)); directory.append(le16(0))
            directory.append(le16(0)); directory.append(le16(0)); directory.append(le32(0)); directory.append(le32(offset)); directory.append(name)
        }
        let directoryOffset = UInt32(archive.count)
        archive.append(directory)
        archive.append(le32(0x0605_4B50)); archive.append(le16(0)); archive.append(le16(0))
        archive.append(le16(UInt16(entries.count))); archive.append(le16(UInt16(entries.count)))
        archive.append(le32(UInt32(directory.count))); archive.append(le32(directoryOffset)); archive.append(le16(0))
        return archive
    }

    static func deflate(_ data: Data) -> Data {
        let input = [UInt8](data)
        var output = [UInt8](repeating: 0, count: input.count + 1024)
        let written = compression_encode_buffer(&output, output.count, input, input.count, nil, COMPRESSION_ZLIB)
        return Data(output.prefix(written))
    }

    private static func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    // MARK: PowerPoint

    struct Slide {
        var file: String
        var title: String?
        var notes: [String]
        var hidden = false
    }

    /// A deck whose slide files are numbered out of order, so only presentation.xml gives the right order.
    static func pptx(_ slides: [Slide]) -> Data {
        let pml = #"xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main""#
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        var entries: [ZipEntry] = []
        var ids = ""
        var presentationRels = ""
        for (index, slide) in slides.enumerated() {
            let id = "rId\(index + 10)"
            ids += #"<p:sldId id="\#(256 + index)" r:id="\#(id)"/>"#
            presentationRels += #"<Relationship Id="\#(id)" Type="\#(rel)/slide" Target="slides/\#(slide.file).xml"/>"#
            let title = slide.title.map { #"<p:sp><p:nvSpPr><p:cNvPr id="2" name="Title"/><p:cNvSpPr/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>\#(escape($0))</a:t></a:r></a:p></p:txBody></p:sp>"# } ?? ""
            let content = #"<p:sp><p:nvSpPr><p:cNvPr id="3" name="Content"/><p:cNvSpPr/><p:nvPr><p:ph idx="1"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>Bullet on the slide</a:t></a:r></a:p></p:txBody></p:sp>"#
            entries.append(ZipEntry(name: "ppt/slides/\(slide.file).xml", data: Data(#"<?xml version="1.0" encoding="UTF-8"?><p:sld \#(pml)\#(slide.hidden ? #" show="0""# : "")><p:cSld><p:spTree>\#(title)\#(content)</p:spTree></p:cSld></p:sld>"#.utf8)))
            if !slide.notes.isEmpty {
                entries.append(ZipEntry(name: "ppt/slides/_rels/\(slide.file).xml.rels", data: Data(#"<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="\#(rel)/slideLayout" Target="../slideLayouts/slideLayout1.xml"/><Relationship Id="rId2" Type="\#(rel)/notesSlide" Target="../notesSlides/notes-\#(slide.file).xml"/></Relationships>"#.utf8)))
                let paragraphs = slide.notes.map { #"<a:p><a:r><a:t>\#(escape($0))</a:t></a:r></a:p>"# }.joined()
                let number = #"<p:sp><p:nvSpPr><p:cNvPr id="4" name="Number"/><p:cNvSpPr/><p:nvPr><p:ph type="sldNum" idx="5"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:fld type="slidenum"><a:t>\#(index + 1)</a:t></a:fld></a:p></p:txBody></p:sp>"#
                entries.append(ZipEntry(name: "ppt/notesSlides/notes-\(slide.file).xml", data: Data(#"<?xml version="1.0"?><p:notes \#(pml)><p:cSld><p:spTree><p:sp><p:nvSpPr><p:cNvPr id="2" name="Image"/><p:cNvSpPr/><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr></p:sp><p:sp><p:nvSpPr><p:cNvPr id="3" name="Notes"/><p:cNvSpPr/><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:txBody>\#(paragraphs)</p:txBody></p:sp>\#(number)</p:spTree></p:cSld></p:notes>"#.utf8)))
            }
        }
        entries.insert(ZipEntry(name: "ppt/presentation.xml", data: Data(#"<?xml version="1.0"?><p:presentation \#(pml)><p:sldIdLst>\#(ids)</p:sldIdLst></p:presentation>"#.utf8)), at: 0)
        entries.insert(ZipEntry(name: "ppt/_rels/presentation.xml.rels", data: Data(#"<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="\#(rel)/slideMaster" Target="slideMasters/slideMaster1.xml"/>\#(presentationRels)</Relationships>"#.utf8)), at: 1)
        entries.insert(ZipEntry(name: "[Content_Types].xml", data: Data("<Types/>".utf8), deflate: false), at: 0)
        return zip(entries)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: Word, as Word writes it: headings come from styles, not from the runs

    static func styledWordDocument() -> Data {
        let w = #"xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main""#
        func p(_ style: String?, _ runs: String) -> String {
            "<w:p>" + (style.map { #"<w:pPr><w:pStyle w:val="\#($0)"/></w:pPr>"# } ?? "") + runs + "</w:p>"
        }
        func r(_ text: String, _ properties: String = "") -> String {
            "<w:r>" + (properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>") + #"<w:t xml:space="preserve">\#(text)</w:t></w:r>"#
        }
        let body = [
            p("Title", r("Launch keynote")),
            p("Heading1", r("Opening")),
            p(nil, r("Good morning. Why do ") + r("smart", "<w:i/>") + r(" people sound unprepared? It is ") + r("where their eyes go", #"<w:rStyle w:val="Strong"/>"#) + r(".")
                + #"<w:del w:id="1"><w:r><w:delText>Deleted words.</w:delText></w:r></w:del>"#),
            p("Quote", r("A whole paragraph set in italic by its style stays plain.")),
            p("Subhead", r("What we built")),
            #"<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr>"# + r("It follows you.") + "</w:p>",
            #"<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr>"# + r("It waits when you go off script.") + "</w:p>",
            "<w:tbl><w:tr><w:tc>" + p(nil, r("A table cell.")) + "</w:tc></w:tr></w:tbl>",
            p(nil, r("Not bold", #"<w:b w:val="0"/>"#) + r(" at the end.")),
        ].joined()
        let styles = """
        <w:styles \(w)><w:docDefaults><w:rPrDefault><w:rPr><w:sz w:val="22"/></w:rPr></w:rPrDefault></w:docDefaults>
        <w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:rPr><w:sz w:val="56"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Subhead"><w:name w:val="Subhead"/><w:basedOn w:val="Heading1"/><w:rPr><w:sz w:val="26"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:rPr><w:i/></w:rPr></w:style>
        <w:style w:type="character" w:styleId="Strong"><w:name w:val="Strong"/><w:rPr><w:b/></w:rPr></w:style>
        </w:styles>
        """
        return zip([
            ZipEntry(name: "[Content_Types].xml", data: Data("<Types/>".utf8)),
            ZipEntry(name: "word/document.xml", data: Data("<w:document \(w)><w:body>\(body)<w:sectPr/></w:body></w:document>".utf8)),
            ZipEntry(name: "word/styles.xml", data: Data(styles.utf8)),
        ])
    }

    // MARK: Word and RTF, written by AppKit

    static func font(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
        var font = NSFont(name: "Helvetica", size: size) ?? .systemFont(ofSize: size)
        if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }

    static func richDocument() -> NSAttributedString {
        let text = NSMutableAttributedString()
        func add(_ string: String, size: CGFloat = 12, bold: Bool = false, italic: Bool = false, list: Bool = false) {
            var attributes: [NSAttributedString.Key: Any] = [.font: font(size, bold: bold, italic: italic)]
            if list {
                let style = NSMutableParagraphStyle()
                style.textLists = [NSTextList(markerFormat: .disc, options: 0)]
                attributes[.paragraphStyle] = style
            }
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        add("Quarterly update\n", size: 24, bold: true)
        add("Opening\n", size: 18, bold: true)
        add("Thank you all for coming. This quarter was ")
        add("really", bold: true)
        add(" good, and I mean ")
        add("every", italic: true)
        add(" word of that.\n")
        add("This whole paragraph is bold because someone pasted it that way, and it should come across as plain text.\n", bold: true)
        add("Plans\n", size: 18, bold: true)
        add("\t•\tHire two engineers\n", list: true)
        add("\t•\tShip the beta\n", list: true)
        add("Questions are welcome at the end.\n")
        return text
    }

    // MARK: PDF, drawn with Core Text

    struct PDFLineSpec {
        var text: String
        var size: CGFloat = 11
        var x: CGFloat = 72
        /// From the top of the page.
        var y: CGFloat
    }

    static func pdf(pages: [[PDFLineSpec]]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for page in pages {
            context.beginPDFPage(nil)
            for line in page {
                let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: [.font: font(line.size)]))
                context.textPosition = CGPoint(x: line.x, y: 792 - line.y - line.size)
                CTLineDraw(ctLine, context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
