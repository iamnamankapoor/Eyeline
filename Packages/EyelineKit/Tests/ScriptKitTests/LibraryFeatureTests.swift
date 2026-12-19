import Foundation
import PDFKit
import Testing
@testable import ScriptKit

@Suite struct ExportTests {
    private let script = Script(title: "Pitch", layout: .cards, targetDuration: 120, body: """
    # Opening
    Hello *everyone*, thanks for coming. [smile]
    <!-- remember the water -->
    - First point
    - Second point

    ---
    Untitled card, snake_case stays.
    """)

    @Test func markdownIsTheBodyWithoutFrontMatter() {
        let markdown = ScriptExport.markdown(script)
        #expect(!markdown.contains("layout:") && !markdown.contains("id:"))
        #expect(markdown.hasPrefix("# Opening\nHello *everyone*"))
    }

    @Test func plainTextKeepsCuesAndDropsMarks() {
        #expect(ScriptExport.plainText(script) == """
        Opening

        Hello everyone, thanks for coming. [smile]

        • First point
        • Second point

        Untitled card, snake_case stays.

        """)
    }

    @Test func pdfIsAPaginatedReadingCopy() throws {
        var long = script
        long.body = (1...12).map { "# Part \($0)\n\n" + String(repeating: "This sentence is part of a long talk [breathe] that needs more than one page. ", count: 12) }.joined(separator: "\n\n")
        let document = try #require(PDFDocument(data: ScriptExport.pdf(long)))
        #expect(document.pageCount >= 3)
        let first = try #require(document.page(at: 0)?.string)
        #expect(first.contains("Pitch") && first.contains("Part 1") && first.contains("[breathe]"))
        #expect(!first.contains("#"), "headings are set as headings, not Markdown")
        #expect(document.page(at: 1)?.string?.contains("2") == true, "pages are numbered")
    }
}

@Suite struct SourceOffsetTests {
    @Test func tokensAndSectionsKnowWhereTheyAreInTheMarkdown() {
        let text = "Intro line.\n<!-- a\nnote -->\n# Pricing 💶\n  It costs *$39*.\n\n---\nLast card."
        let parsed = ScriptParser.parse(text)
        let utf16 = Array(text.utf16)
        func word(at offset: Int, length: Int) -> String { String(decoding: utf16[offset..<(offset + length)], as: UTF16.self) }
        for token in parsed.tokens where !token.isEmphasized {
            #expect(word(at: token.sourceOffset, length: token.text.utf16.count) == token.text)
        }
        #expect(parsed.sections.map(\.sourceOffset) == [0, (text as NSString).range(of: "# Pricing").location, (text as NSString).range(of: "---").location])
        let caret = (text as NSString).range(of: "costs").location + 2
        #expect(parsed.section(atSourceOffset: caret) == 1)
        #expect(parsed.tokens[parsed.token(atSourceOffset: caret)].text == "costs")
    }
}

@Suite struct VersionTests {
    @Test func savesCloseTogetherKeepOneVersion() throws {
        var store = ScriptStore(folder: FileManager.default.temporaryDirectory.appending(path: "eyeline-versions-\(UUID().uuidString)"))
        nonisolated(unsafe) var clock = Date(timeIntervalSince1970: 1_000_000)
        store.now = { clock }
        store.versionInterval = 300
        var script = Script(title: "Talk", body: "one")
        let url = try store.save(script, at: nil)
        for (body, minutes) in [("two", 1.0), ("three", 2.0), ("four", 10.0)] {
            clock = Date(timeIntervalSince1970: 1_000_000 + minutes * 60)
            script.body = body
            try store.save(script, at: url)
        }
        let history = try store.history(of: script.id)
        #expect(history.count == 2, "one version for the burst of typing, one after the pause")
        #expect(try store.load(history[0].url).body == "three")
        #expect(history[0].date == Date(timeIntervalSince1970: 1_000_000 + 600))

        script.body = "restored"
        clock += 1
        try store.save(script, at: url, keepingVersion: true)
        #expect(try store.history(of: script.id).count == 3, "restoring always keeps what was there")
    }

    @Test func pinnedCardsRoleSurvivesASave() {
        let script = Script(title: "Pinned cards", layout: .cards, isPinnedCards: true, body: "# Pricing\nIt costs $39.")
        #expect(Script(fileContents: script.serialized(), fallbackTitle: "Pinned cards") == script)
    }
}

@Suite struct SearchTests {
    @Test func findsEachLineOnceAndPointsAtTheMatch() {
        let body = "# Pricing\nThe plan costs 💶39 a month.\nAsk about PRICING later.\nNothing here."
        let matches = ScriptSearch.matches(of: "pricing", in: body)
        #expect(matches.map(\.excerpt) == ["Pricing", "Ask about PRICING later."])
        let second = matches[1]
        #expect((body as NSString).substring(with: NSRange(location: second.location, length: second.length)) == "PRICING")
        #expect(second.excerpt[second.excerptRange] == "PRICING")
        #expect(ScriptSearch.matches(of: "  ", in: body).isEmpty)
    }

    @Test func longLinesAreCutAroundTheMatch() {
        let line = String(repeating: "lead in words ", count: 8) + "the needle" + String(repeating: " and then more words", count: 8)
        let match = ScriptSearch.matches(of: "needle", in: line)[0]
        #expect(match.excerpt.hasPrefix("…") && match.excerpt.hasSuffix("…"))
        #expect(match.excerpt.count < 100 && match.excerpt[match.excerptRange] == "needle")
    }

    @Test func cardsRankByNumberThenTitleThenText() {
        let cards = [("Opening", "Hello there"), ("Pricing", "It costs money"), ("Objections: price", "Too expensive"), ("Close", "Ask for the price")]
            .map { CardSearch.Card(title: $0.0, text: $0.1) }
        #expect(CardSearch.rank("pri", in: cards) == [1, 2, 3])
        #expect(CardSearch.rank("2", in: cards) == [1])
        #expect(CardSearch.rank("", in: cards) == [0, 1, 2, 3])
        #expect(CardSearch.rank("zzz", in: cards).isEmpty)
    }
}

@Suite struct ScheduleTests {
    @Test func aheadAndBehindAgainstTheTarget() {
        // 120 spoken words to say in 60 seconds: two words a second. Headings and cues take no time.
        let body = "# Intro\n" + (1...60).map { "w\($0)" }.joined(separator: " ") + " [pause]\n# Next\n" + (61...120).map { "w\($0)" }.joined(separator: " ")
        let parsed = ScriptParser.parse(body)
        let schedule = ReadingSchedule(tokens: parsed.tokens, target: 60)
        #expect(schedule.totalWords == 120)
        let word40 = Double(parsed.tokens.firstIndex { $0.text == "w41" }!)
        #expect(schedule.lead(position: word40, elapsed: 20) == 0)
        #expect(schedule.lead(position: word40, elapsed: 30) == -10)
        #expect(schedule.lead(position: word40, elapsed: 10) == 10)
        #expect(parsed.tokens[schedule.expectedPosition(elapsed: 35)].text == "w71")
        #expect(schedule.lead(position: Double(parsed.tokens.count), elapsed: 90) == -30, "past the target, the speaker falls further behind")
    }

    /// Third MCP pass, 2: right after a jump with no time elapsed, the lead read "22 seconds ahead" before a word was said.
    @Test func aheadAndBehindWaitUntilTheSpeakerHasBeenGoing() {
        let parsed = ScriptParser.parse((1...120).map { "w\($0)" }.joined(separator: " "))
        let schedule = ReadingSchedule(tokens: parsed.tokens, target: 60)
        let word80 = Double(parsed.tokens.firstIndex { $0.text == "w81" }!)
        #expect(ReadingSchedule.leadAfter == 5)
        #expect(schedule.lead(position: word80, elapsed: 0) == nil, "a jump ahead before any time has passed is not being ahead")
        #expect(schedule.lead(position: 0, elapsed: 0) == nil, "at rest at the start there is no lead either")
        #expect(schedule.lead(position: word80, elapsed: 4.9) == nil)
        #expect(schedule.lead(position: word80, elapsed: 5) == 35)
    }
}

/// Third MCP pass, 1: after "make the pricing card shorter", a cards deck was told to add 56 words.
@Suite struct TargetFitTests {
    // At 150 words a minute, 225 words fill 90 seconds.
    @Test func aScrollScriptIsALengthToHit() {
        let near = TargetFit(words: 217, targetSeconds: 90, wordsPerMinute: 150, layout: .scroll)
        #expect(near.rule == .length && near.fits && near.toleranceSeconds == 5 && near.secondsOver == -3 && near.wordsToAdd == nil)
        let short = TargetFit(words: 210, targetSeconds: 90, wordsPerMinute: 150, layout: .scroll)
        #expect(!short.fits && short.wordsToAdd == 15 && short.wordsToCut == nil)
        let over = TargetFit(words: 230, targetSeconds: 90, wordsPerMinute: 150, layout: .scroll)
        #expect(!over.fits && over.wordsToCut == 5 && over.secondsOver == 2)
        #expect(TargetFit(words: 1_450, targetSeconds: 600, wordsPerMinute: 150, layout: .scroll).toleranceSeconds == 30)
    }

    @Test func cardsTreatTheTargetAsACeiling() {
        let short = TargetFit(words: 100, targetSeconds: 90, wordsPerMinute: 150, layout: .cards)
        #expect(short.rule == .ceiling && short.fits && short.secondsOver == -50)
        #expect(short.wordsToAdd == nil && short.toleranceSeconds == nil, "a short deck is never told to grow")
        #expect(TargetFit(words: 225, targetSeconds: 90, wordsPerMinute: 150, layout: .cards).fits)
        let over = TargetFit(words: 240, targetSeconds: 90, wordsPerMinute: 150, layout: .cards)
        #expect(!over.fits && over.wordsToCut == 15 && over.secondsOver == 6 && over.wordsToAdd == nil)
    }
}
