import AppKit
import Foundation
import PDFKit
import Testing
@testable import ScriptKit

@Suite struct ZipArchiveTests {
    @Test func readsStoredAndDeflatedEntries() throws {
        let text = Data(String(repeating: "Speaker notes compress well. ", count: 200).utf8)
        let archive = try ZipArchive(Fixtures.zip([
            Fixtures.ZipEntry(name: "stored.txt", data: Data("plain".utf8), deflate: false),
            Fixtures.ZipEntry(name: "folder/deflated.xml", data: text),
            Fixtures.ZipEntry(name: "empty", data: Data(), deflate: false),
        ]))
        #expect(try archive.contents(of: "stored.txt") == Data("plain".utf8))
        #expect(try archive.contents(of: "folder/deflated.xml") == text)
        #expect(try archive.contents(of: "empty") == Data())
        #expect(try archive.contents(of: "missing") == nil)
    }

    @Test func refusesWhatItCannotTrust() throws {
        #expect(throws: ZipArchive.Failure.notAZip) { try ZipArchive(Data("not a zip at all, just some text".utf8)) }

        let wrongChecksum = try ZipArchive(Fixtures.zip([Fixtures.ZipEntry(name: "a", data: Data("hello".utf8), crc: 1)]))
        #expect(throws: ZipArchive.Failure.damaged) { try wrongChecksum.contents(of: "a") }

        let otherMethod = try ZipArchive(Fixtures.zip([Fixtures.ZipEntry(name: "a", data: Data("hello".utf8), deflate: false, method: 12)]))
        #expect(throws: ZipArchive.Failure.unsupported) { try otherMethod.contents(of: "a") }

        // An entry that claims to expand to 2 GB is refused before anything is allocated.
        let bomb = try ZipArchive(Fixtures.zip([Fixtures.ZipEntry(name: "a", data: Data("tiny".utf8), declaredSize: 2_000_000_000)]))
        #expect(throws: ZipArchive.Failure.tooLarge) { try bomb.contents(of: "a") }

        let whole = Fixtures.zip([Fixtures.ZipEntry(name: "a", data: Data(String(repeating: "x", count: 500).utf8))])
        var cut = whole
        cut.removeSubrange(20..<60)
        #expect(throws: ZipArchive.Failure.self) { try ZipArchive(cut).contents(of: "a") }
    }
}

@Suite struct PresentationImportTests {
    @Test func oneCardPerSlideWithNotesInShowOrder() throws {
        // Files are named against their order; presentation.xml lists "intro" first.
        let deck = Fixtures.pptx([
            Fixtures.Slide(file: "slide9", title: "Welcome", notes: ["Thanks for joining.", "Introduce the team."]),
            Fixtures.Slide(file: "slide2", title: "Pricing & plans", notes: ["It costs $39 a month."]),
            Fixtures.Slide(file: "slide5", title: "Chart", notes: []),
            Fixtures.Slide(file: "slide1", title: nil, notes: ["Any questions?"]),
            Fixtures.Slide(file: "slide3", title: "Backup", notes: ["Only if asked."], hidden: true),
            Fixtures.Slide(file: "slide4", title: "Thanks", notes: []),
        ])
        let document = try DocumentImporter.importDocument(at: try Fixtures.write(deck, named: "Sales deck.pptx"))
        #expect(document.title == "Sales deck")
        #expect(document.layout == .cards)
        #expect(document.body == """
        # Welcome

        Thanks for joining.

        Introduce the team.

        # Pricing & plans

        It costs $39 a month.

        # Slide 4

        Any questions?
        """)
        #expect(document.notes == ["2 slides had no notes and were skipped.", "1 hidden slide was skipped."])
        #expect(!document.body.contains("Bullet on the slide"), "slide text is not speaker notes")
    }

    @Test func aDeckWithoutNotesSaysSo() throws {
        let deck = Fixtures.pptx([Fixtures.Slide(file: "slide1", title: "Only", notes: []), Fixtures.Slide(file: "slide2", title: "Slides", notes: [])])
        #expect(throws: DocumentImportError.noSpeakerNotes(slides: 2)) {
            try DocumentImporter.importDocument(at: try Fixtures.write(deck, named: "Deck.pptx"))
        }
    }
}

@Suite struct RichTextImportTests {
    @Test func wordHeadingsEmphasisAndListsBecomeMarkdown() throws {
        let attributed = Fixtures.richDocument()
        let data = try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        let document = try DocumentImporter.importDocument(at: try Fixtures.write(data, named: "Update.docx"))
        #expect(document.title == "Quarterly update", "a title right before the first heading becomes the script title")
        #expect(document.body == """
        # Opening

        Thank you all for coming. This quarter was **really** good, and I mean *every* word of that.

        This whole paragraph is bold because someone pasted it that way, and it should come across as plain text.

        # Plans

        Hire two engineers

        Ship the beta

        Questions are welcome at the end.
        """)
    }

    @Test func wordStylesGiveHeadingsTitleAndEmphasis() throws {
        let document = try DocumentImporter.importDocument(at: try Fixtures.write(Fixtures.styledWordDocument(), named: "Keynote.docx"))
        #expect(document.title == "Launch keynote")
        #expect(document.body == """
        # Opening

        Good morning. Why do *smart* people sound unprepared? It is **where their eyes go**.

        A whole paragraph set in italic by its style stays plain.

        # What we built

        It follows you.

        It waits when you go off script.

        A table cell.

        Not bold at the end.
        """)
    }

    @Test func rtfReadsTheSameWay() throws {
        let attributed = Fixtures.richDocument()
        let data = try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let document = try DocumentImporter.importDocument(at: try Fixtures.write(data, named: "Update.rtf"))
        let parsed = ScriptParser.parse(document.body)
        #expect(parsed.sections.map(\.title) == ["Opening", "Plans"])
        #expect(document.body.contains("**really**"))
    }

    @Test func boldEverywhereIsNotAHeading() {
        let paragraphs = (1...4).map { RichTextImport.Paragraph(runs: [.init(text: "Line \($0) of a document set in bold", bold: true)]) }
        #expect(RichTextImport.markdown(from: paragraphs).body.contains("#") == false)
    }
}

@Suite struct PDFImportTests {
    private let long1 = "We are launching the new reader in March, and this plan explains how we will get"
    private let long2 = "there, who does what, and what we expect to learn from the first customers who"

    @Test func reflowsLinesIntoParagraphsAndDropsPageFurniture() throws {
        typealias L = Fixtures.PDFLineSpec
        let header = L(text: "ACME Confidential", size: 9, y: 36)
        let pages: [[L]] = [
            [header, L(text: "Launch plan", size: 20, y: 80),
             L(text: long1, y: 120), L(text: long2, y: 134), L(text: "try it.", y: 148),
             L(text: "The second paragraph starts here and runs on for a while so that it wraps onto", y: 176),
             L(text: "another line with a word that is broken by a hyphen at the end, impor-", y: 190),
             L(text: "1", size: 9, x: 300, y: 750)],
            [header, L(text: "tant to keep, which continues on the next page and then ends here.", y: 80),
             L(text: "Third paragraph.", y: 108), L(text: "Page 2 of 3", size: 9, x: 280, y: 750)],
            [header, L(text: "Closing", size: 20, y: 80), L(text: "Thanks for reading.", y: 120), L(text: "3", size: 9, x: 300, y: 750)],
        ]
        let document = try DocumentImporter.importDocument(at: try Fixtures.write(Fixtures.pdf(pages: pages), named: "Plan.pdf"))
        #expect(document.body == """
        # Launch plan

        \(long1) \(long2) try it.

        The second paragraph starts here and runs on for a while so that it wraps onto another line with a word that is broken by a hyphen at the end, important to keep, which continues on the next page and then ends here.

        Third paragraph.

        # Closing

        Thanks for reading.
        """)
        #expect(document.notes == ["The header or footer repeated on each page was left out."])
    }

    @Test func aPDFWithoutTextIsCalledAScan() throws {
        let empty = Fixtures.pdf(pages: [[], []])
        #expect(throws: DocumentImportError.scannedPDF) {
            try DocumentImporter.importDocument(at: try Fixtures.write(empty, named: "Scan.pdf"))
        }
    }
}

@Suite struct TextImportTests {
    @Test func markdownFromOtherAppsIsBroughtIntoEyelinesSubset() throws {
        let text = """
        ---
        title: "Keynote talk"
        tags: [launch]
        ---
        Opening
        =======

        Read the [full post](https://example.com) first. ![diagram](d.png)
        > Quoted line.

        ***

        Next card with a [pause] cue.\r\n
        """
        let document = try DocumentImporter.importDocument(at: try Fixtures.write(Data(text.utf8), named: "talk.md"))
        #expect(document.title == "Keynote talk")
        #expect(document.body == "# Opening\n\nRead the full post first.\nQuoted line.\n\n---\n\nNext card with a [pause] cue.")
    }

    @Test func eyelinesOwnFilesKeepTheirLayout() throws {
        let file = Script(title: "Call", layout: .cards, body: "# One\nHello.").serialized()
        let document = try DocumentImporter.importDocument(at: try Fixtures.write(Data(file.utf8), named: "Call.md"))
        #expect(document.layout == .cards && document.body == "# One\nHello.")
    }

    @Test func filesEyelineCannotReadExplainWhy() throws {
        #expect(throws: DocumentImportError.keynote) { try DocumentImporter.importDocument(at: try Fixtures.write(Data("x".utf8), named: "Deck.key")) }
        #expect(throws: DocumentImportError.pages) { try DocumentImporter.importDocument(at: try Fixtures.write(Data("x".utf8), named: "Doc.pages")) }
        #expect(throws: DocumentImportError.unsupported("xlsx")) { try DocumentImporter.importDocument(at: try Fixtures.write(Data("x".utf8), named: "Sheet.xlsx")) }
        #expect(throws: DocumentImportError.empty) { try DocumentImporter.importDocument(at: try Fixtures.write(Data(" \n\n".utf8), named: "Blank.txt")) }
        #expect(throws: DocumentImportError.damaged) { try DocumentImporter.importDocument(at: try Fixtures.write(Data("not a deck".utf8), named: "Broken.pptx")) }
        #expect(DocumentImportError.keynote.localizedDescription.contains("File > Export To > PowerPoint"))
    }
}
