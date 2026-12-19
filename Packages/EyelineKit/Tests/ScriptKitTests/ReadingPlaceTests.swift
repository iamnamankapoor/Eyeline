import Foundation
import Testing
@testable import ScriptKit

@Suite struct ReadingPlaceTests {
    /// Four cards of 8, 11, 19 and 25 spoken words, with headings and a cue that are not said.
    let deck = ScriptParser.parse("""
    # Opening
    Thanks for making time today. [smile] How are you?

    # Pricing
    It is thirty-nine dollars once, per person. No subscription at all.

    # Objection: we already use notes
    Notes pull your eyes away from people you see. This sits under the camera, so you keep eye contact.

    # Close
    Shall we set up a trial for your team this week? I can send the link now, and we can talk again on Friday afternoon.
    """)

    @Test func progressCountsOnlySpokenWords() {
        let counts = SpokenWordCounts(deck.tokens)
        let all = 0..<deck.tokens.count
        #expect(deck.spokenWordCount == 63)
        #expect(counts.fraction(at: Double(deck.sections[0].body.lowerBound), within: all) == 0, "the heading before the first word does not count")
        let third = Double(deck.sections[2].body.lowerBound)
        #expect(abs(counts.fraction(at: third, within: all) - 19.0 / 63) < 0.0001, "card 3 starts after 19 of 63 words")
        #expect(counts.fraction(at: third, within: deck.sections[2].tokens) == 0, "and at its own start within the card")
        #expect(counts.fraction(at: Double(deck.sections[2].tokens.upperBound), within: deck.sections[2].tokens) == 1)
        #expect(counts.fraction(at: Double(deck.tokens.count), within: all) == 1)
        let cue = deck.tokens.firstIndex { $0.kind == .cue }!
        #expect(counts.words(before: Double(cue)) == counts.words(before: Double(cue + 1)), "a cue takes no words")
        #expect(counts.words(before: 0.5) == 0, "inside the heading nothing has been said")
    }

    // Fourth pass, 4. "'exactly where I was' would land at the section's start."
    @Test func aPlaceInASectionIsCountedInSpokenWordsAndFoundAgain() {
        let counts = SpokenWordCounts(deck.tokens)
        let card = 2
        #expect(deck.token(atWord: 0, inSection: card) == deck.sections[card].body.lowerBound, "word 0 is the first spoken word, after the heading")
        for words in 0...19 {
            let token = deck.token(atWord: words, inSection: card)
            #expect(Int(counts.words(before: Double(token))) - 19 == words, "\(words) words into card 3")
        }
        #expect(deck.token(atWord: 19, inSection: card) == deck.sections[card].tokens.upperBound, "after its last word, the section's end")
        let first = deck.token(atWord: 4, inSection: 0)
        #expect(deck.tokens[first].text == "today.", "the cue is skipped")
        #expect(deck.tokens[deck.token(atWord: 5, inSection: 0)].text == "How")
    }

    @Test func aCardReadsAsItsHeadingAndText() {
        #expect(deck.text(of: deck.sections[0].tokens) == "# Opening\nThanks for making time today. [smile] How are you?")
        let twoParagraphs = ScriptParser.parse("# A\nOne two.\n\nThree [pause] four.")
        #expect(twoParagraphs.text(of: twoParagraphs.sections[0].tokens) == "# A\nOne two.\n\nThree [pause] four.")
    }

    @Test func theReadingWindowIsWholeSentences() {
        let script = ScriptParser.parse("# Intro\nFirst sentence here. Second one! Third? Fourth sentence.\n\nNew paragraph starts. Last.")
        let second = script.tokens.firstIndex { $0.text == "one!" }!
        let window = script.sentences(at: second, following: 1, within: 0..<script.tokens.count)
        #expect(script.text(of: window) == "Second one! Third?", "from the start of the sentence at the reading line, through the next")
        let fourth = script.tokens.firstIndex { $0.text == "Fourth" }!
        #expect(script.text(of: script.sentences(at: fourth, following: 2, within: 0..<script.tokens.count)) == "Fourth sentence.\n\nNew paragraph starts. Last.")
        #expect(script.text(of: script.sentences(at: 0, following: 0, within: 0..<script.tokens.count)) == "# Intro\nFirst sentence here.", "a heading is not a sentence: the one after it comes with it")
        let end = script.sentences(at: script.tokens.count, following: 2, within: 0..<script.tokens.count)
        #expect(script.text(of: end) == "Last.", "at the end, the last sentence")
    }

    /// Found in a live session on 2026-12-19: a `[pause]` on a line of its own took one of the three sentences.
    @Test func cuesAndHeadingsAreNotSentences() {
        let script = ScriptParser.parse("One comes first.\n\n[pause]\n\nTwo follows. [Look up.]\n\n# Next\nThree ends it. Four is not shown.")
        let window = script.sentences(at: 0, following: 2, within: 0..<script.tokens.count)
        #expect(script.text(of: window) == "One comes first.\n\n[pause]\n\nTwo follows. [Look up.]\n\n# Next\nThree ends it.")
        let cue = script.tokens.firstIndex { $0.text == "[pause]" }!
        #expect(script.text(of: script.sentences(at: cue, following: 0, within: 0..<script.tokens.count)) == "[pause]\n\nTwo follows.", "a reading line on a cue shows the sentence after it")
    }
}
