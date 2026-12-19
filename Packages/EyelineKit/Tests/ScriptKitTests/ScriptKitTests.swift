import Foundation
import Testing
@testable import ScriptKit

@Suite struct ScriptParserTests {
    @Test func headingsAndRulesSplitSections() {
        let parsed = ScriptParser.parse("# Intro\nHello there.\n\n## Pricing\nIt costs $39.\n\n---\nUntitled card here.")
        #expect(parsed.sections.count == 3)
        #expect(parsed.sections[0].title == "Intro")
        #expect(parsed.sections[1].title == "Pricing")
        #expect(parsed.sections[2].title == nil)
        #expect(parsed.title(of: 2) == "Untitled card here.")
        #expect(parsed.spokenWordCount == 8)
    }

    @Test func textBeforeFirstHeadingIsItsOwnSection() {
        let parsed = ScriptParser.parse("Opening line.\n\n# Next\nMore.")
        #expect(parsed.sections.count == 2)
        #expect(parsed.sections[0].title == nil)
        #expect(parsed.tokens[parsed.sections[0].body].map(\.text) == ["Opening", "line."])
    }

    @Test func bracketedCuesAreNotSpoken() {
        let parsed = ScriptParser.parse("Welcome [pause for two seconds] everyone.")
        #expect(parsed.tokens.map(\.kind) == [.spoken, .cue, .cue, .cue, .cue, .spoken])
        #expect(parsed.spokenWordCount == 2)
    }

    @Test func emphasisMarkersAreRemovedAndRemembered() {
        let parsed = ScriptParser.parse("This is **really important** stuff, *truly*.")
        #expect(parsed.tokens.map(\.text) == ["This", "is", "really", "important", "stuff,", "truly."])
        #expect(parsed.tokens.map(\.isEmphasized) == [false, false, true, true, false, true])
    }

    @Test func blankLinesStartParagraphs() {
        let parsed = ScriptParser.parse("One two.\n\nThree four.\nFive.")
        #expect(parsed.tokens.map(\.startsParagraph) == [true, false, true, false, false])
    }

    @Test func commentsAndListMarkersAreDropped() {
        let parsed = ScriptParser.parse("<!-- note to self -->\n- First point\n2. Second point")
        #expect(parsed.tokens.map(\.text) == ["First", "point", "Second", "point"])
    }

    @Test func emptyScriptHasOneEmptySection() {
        let parsed = ScriptParser.parse("")
        #expect(parsed.sections.count == 1)
        #expect(parsed.tokens.isEmpty)
    }
}

@Suite struct ScriptFileTests {
    @Test func frontMatterRoundTrips() {
        let script = Script(title: "Pitch", layout: .cards, targetDuration: 300, body: "# One\nHello.")
        let loaded = Script(fileContents: script.serialized(), fallbackTitle: "Pitch")
        #expect(loaded == script)
    }

    @Test func plainMarkdownLoadsWithDefaults() {
        let loaded = Script(fileContents: "Just words.", fallbackTitle: "Notes")
        #expect(loaded.title == "Notes")
        #expect(loaded.layout == .scroll)
        #expect(loaded.body == "Just words.")
    }

    /// Found in a live session on 2026-12-19: a final newline added in another editor was dropped by the next edit,
    /// because loading trimmed it from the body and saving had nothing to put back.
    @Test func aFileRoundTripsByteForByte() {
        let header = "---\nid: 0E7DF5F9-1831-438B-8CCD-FCCB1C520CC1\nlayout: cards\ntarget: 90\n---\n\n"
        for ending in ["", "\n", "\n\n"] {
            for body in ["# One\nHello.\n\n# Two\nAny questions?" + ending, "\nA blank line first." + ending, ending] {
                let file = header + body
                let loaded = Script(fileContents: file, fallbackTitle: "Talk")
                #expect(loaded.body == body, "the body is everything after the front matter's blank line: \(file.debugDescription)")
                #expect(loaded.serialized() == file, "and saving it gives back the same bytes: \(file.debugDescription)")
            }
            let plain = "# Notes\n\nNo front matter." + ending
            let loaded = Script(fileContents: plain, fallbackTitle: "Notes")
            #expect(loaded.body == plain, "a file without front matter is all body, final newlines included")
            #expect(loaded.serialized().hasSuffix("---\n\n" + plain), "saving it puts front matter before the same bytes")
            #expect(Script(fileContents: loaded.serialized(), fallbackTitle: "Notes") == loaded)
        }
    }

    @Test func bodyThatStartsWithARuleIsNotMistakenForFrontMatter() {
        let text = "---\nFirst card\n---\nSecond card"
        let loaded = Script(fileContents: text, fallbackTitle: "Cards")
        #expect(loaded.body == text)
    }
}

@Suite struct ScriptStoreTests {
    private func temporaryStore() -> ScriptStore {
        ScriptStore(folder: FileManager.default.temporaryDirectory.appending(path: "eyeline-tests-\(UUID().uuidString)"))
    }

    @Test func saveListLoadRename() throws {
        let store = temporaryStore()
        var script = Script(title: "Demo", body: "Hello world.")
        let url = try store.save(script, at: nil)
        #expect(try store.list().map(\.title) == ["Demo"])
        #expect(try store.list().first?.wordCount == 2)

        script.title = "Demo v2"
        let renamed = try store.save(script, at: url)
        #expect(renamed.lastPathComponent == "Demo v2.md")
        #expect(try store.list().map(\.title) == ["Demo v2"])
        #expect(try store.load(renamed).id == script.id)
    }

    @Test func savingOverAnotherScriptsTitleFails() throws {
        let store = temporaryStore()
        try store.save(Script(title: "A", body: "one"), at: nil)
        #expect(throws: ScriptStoreError.self) {
            try store.save(Script(title: "A", body: "two"), at: nil)
        }
    }

    @Test func earlierSavesAreKeptAsVersions() throws {
        var store = temporaryStore()
        store.versionLimit = 2
        var script = Script(title: "Doc", body: "v1")
        let url = try store.save(script, at: nil)
        for body in ["v2", "v3", "v4"] {
            script.body = body
            try store.save(script, at: url)
        }
        let versions = try store.versions(of: script.id)
        #expect(versions.count == 2)
        #expect(try String(contentsOf: versions[0], encoding: .utf8).hasSuffix("v3"))
    }
}
