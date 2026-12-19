import Foundation
import Testing
@testable import ScriptKit

@Suite struct SectionEditingTests {
    let script = "Before any heading.\n\n# Opening\nHello there.\n\n# Numbers\n\nUp 12%.\n\n# Close\nThanks."

    @Test func aMiddleSectionChangesAndTheRestStaysAsWritten() {
        let edited = SectionEditing.replacingBody(ofSection: 2, in: script, with: "Up 15%, and costs fell.")
        #expect(edited == "Before any heading.\n\n# Opening\nHello there.\n\n# Numbers\n\nUp 15%, and costs fell.\n\n# Close\nThanks.")
    }

    @Test func theLastSectionAndTheTextBeforeTheFirstHeading() {
        #expect(SectionEditing.replacingBody(ofSection: 3, in: script, with: "Thank you all.") == "Before any heading.\n\n# Opening\nHello there.\n\n# Numbers\n\nUp 12%.\n\n# Close\nThank you all.")
        #expect(SectionEditing.replacingBody(ofSection: 0, in: script, with: "A new start.")?.hasPrefix("A new start.\n\n# Opening\nHello there.") == true)
    }

    @Test func aRepeatedHeadingIsNotDoubled() {
        let edited = SectionEditing.replacingBody(ofSection: 1, in: script, with: "# opening\nGood morning.")
        #expect(edited?.contains("# Opening\nGood morning.\n\n# Numbers") == true)
        #expect(edited?.components(separatedBy: "Opening").count == 2)
    }

    @Test func sectionsOpenedByARuleAndMissingSections() {
        let cards = "First card.\n---\nSecond card.\n---\nThird card."
        #expect(SectionEditing.replacingBody(ofSection: 1, in: cards, with: "Changed.") == "First card.\n---\nChanged.\n---\nThird card.")
        #expect(SectionEditing.replacingBody(ofSection: 7, in: cards, with: "x") == nil)
        #expect(SectionEditing.replacingBody(ofSection: 0, in: "", with: "Hello.") == "Hello.")
        #expect(SectionEditing.replacingBody(ofSection: 1, in: "# A\nOne.\n# B", with: "Two.") == "# A\nOne.\n# B\nTwo.", "an empty last section gets its text without a trailing newline")
    }

    /// Found in a live session on 2026-12-19: replacing the last section added a newline the others did not get.
    @Test func replacingASectionWithItsOwnTextChangesNothing() {
        let bodies = ["Before any heading.", "Hello there.", "Up 12%.", "Thanks."]
        for file in [script, script + "\n", script + "\n\n", "# Only\n\nOne section.\n"] {
            let parsed = ScriptParser.parse(file)
            for index in parsed.sections.indices {
                let own = file.hasPrefix("Before") ? bodies[index] : "One section."
                #expect(SectionEditing.replacingBody(ofSection: index, in: file, with: own) == file, "section \(index + 1) of \(file.debugDescription)")
                #expect(SectionEditing.replacingBody(ofSection: index, in: file, with: "\n\(own)\n\n") == file, "surrounding blank lines in the new text do not matter")
            }
        }
    }

    @Test func aChangedSectionKeepsTheSpacingAroundIt() {
        #expect(SectionEditing.replacingBody(ofSection: 3, in: script + "\n", with: "Bye.") == script.replacingOccurrences(of: "Thanks.", with: "Bye.") + "\n", "the last section keeps the file's trailing newline")
        #expect(SectionEditing.replacingBody(ofSection: 3, in: script, with: "Bye.") == script.replacingOccurrences(of: "Thanks.", with: "Bye."), "and adds none when there was none")
        #expect(SectionEditing.replacingBody(ofSection: 1, in: script, with: "Hi.") == script.replacingOccurrences(of: "Hello there.", with: "Hi."), "the first heading's section")
        #expect(SectionEditing.replacingBody(ofSection: 2, in: script, with: "Down.") == script.replacingOccurrences(of: "Up 12%.", with: "Down."), "a middle section with blank lines around it")
    }

    @Test func findingASectionByItsHeading() {
        let parsed = ScriptParser.parse(script)
        #expect(SectionEditing.section(headed: "  numbers ", in: parsed) == .found(2))
        #expect(SectionEditing.section(headed: "## Close", in: parsed) == .found(3))
        #expect(SectionEditing.section(headed: "Nope", in: parsed) == .none)
    }

    // Fourth pass, 1. "`heading: "objection"` returned 'No single section … is headed "objection"'."
    @Test func aHeadingCanBeGivenInPartButATieIsNeverGuessed() {
        let headings: [String?] = [nil, "Opening", "Objection: we already use notes", "Objection: price", "Price and close", "Pricing", "We close"]
        #expect(SectionEditing.section(headed: "OPENING!", among: headings) == .found(1), "exact, ignoring case and punctuation")
        #expect(SectionEditing.section(headed: "objection we already", among: headings) == .found(2), "starts with the words")
        #expect(SectionEditing.section(headed: "notes", among: headings) == .found(2), "contains the word")
        #expect(SectionEditing.section(headed: "close price", among: headings) == .found(4), "contains all the words, in any order")
        #expect(SectionEditing.section(headed: "objection price", among: headings) == .found(3), "an exact heading wins over one that contains its words")
        #expect(SectionEditing.section(headed: "objection", among: headings) == .ambiguous([2, 3]), "two start with it")
        #expect(SectionEditing.section(headed: "price", among: headings) == .found(4), "one that starts with it wins over one that contains it")
        #expect(SectionEditing.section(headed: "close", among: headings) == .ambiguous([4, 6]), "two contain it at the same level")
        #expect(SectionEditing.section(headed: "pri", among: headings) == .none, "whole words only")
        #expect(SectionEditing.section(headed: "#", among: headings) == .none)
        #expect(SectionEditing.section(headed: "opening", among: ["Opening", "opening."]) == .ambiguous([0, 1]), "two equal headings are a tie")
    }

    @Test func aFileWithoutAnIdKeepsTheSameOneUntilSaved() {
        let first = Script(fileContents: "# Hello\nThere.", fallbackTitle: "Notes")
        let again = Script(fileContents: "# Hello\nThere, changed.", fallbackTitle: "Notes")
        let other = Script(fileContents: "# Hello\nThere.", fallbackTitle: "Other notes")
        #expect(first.id == again.id && first.id != other.id)
        let saved = Script(fileContents: first.serialized(), fallbackTitle: "Renamed")
        #expect(saved.id == first.id, "once saved, the id in the file wins")
    }
}

@Suite struct StoreRenameTests {
    let store = ScriptStore(folder: FileManager.default.temporaryDirectory.appending(path: "eyeline-rename-\(UUID().uuidString)", directoryHint: .isDirectory))

    @Test func savingAtAPathSpelledAnotherWayIsNotARename() throws {
        var script = Script(title: "Pitch", body: "One.")
        let url = try store.save(script, at: nil)
        // The same file reached through /private, as lists of a temporary folder can spell it.
        let other = URL(filePath: url.resolvingSymlinksInPath().path)
        script.body = "Two."
        let saved = try store.save(script, at: other)
        #expect(try store.load(saved).body == "Two." && (try store.list()).count == 1)
    }

    @Test func aTitleThatChangesOnlyInCaseRenamesTheFile() throws {
        var script = Script(title: "pitch", body: "One.")
        let url = try store.save(script, at: nil)
        script.title = "Pitch"
        let saved = try store.save(script, at: url)
        #expect(saved.lastPathComponent == "Pitch.md")
        let names = try FileManager.default.contentsOfDirectory(atPath: store.folder.path).filter { !$0.hasPrefix(".") }
        #expect(names == ["Pitch.md"])
    }
}

@Suite struct StoreUnchangedTests {
    let store = ScriptStore(folder: FileManager.default.temporaryDirectory.appending(path: "eyeline-unchanged-\(UUID().uuidString)", directoryHint: .isDirectory))

    func modified(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    /// Found in a live session on 2026-12-19: every tool call re-saved the open script, moving its modification date.
    @Test func savingWhatIsAlreadyThereLeavesTheFileAlone() throws {
        let script = Script(title: "Start here", body: "# One\n\nHello.")
        let url = try store.save(script, at: nil)
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
        let bytes = try Data(contentsOf: url)

        #expect(try store.save(script, at: url) == url)
        #expect(try store.save(script, at: url, keepingVersion: true) == url)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(modified(url) == past, "the modification date stays")
        #expect(try store.history(of: script.id).isEmpty, "and no version is kept of an unchanged script")

        var changed = script
        changed.body += " Again."
        try store.save(changed, at: url)
        #expect(modified(url) != past, "a real change is written")
        try? FileManager.default.removeItem(at: store.folder)
    }
}
