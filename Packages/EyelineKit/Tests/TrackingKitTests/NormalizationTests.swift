import Foundation
import Testing
@testable import TrackingKit

@Suite struct NormalizationTests {
    let form = SpokenForm(locale: Locale(identifier: "en_US"))

    func spoken(_ text: String) -> [String] {
        text.split(separator: " ").flatMap { form.tokens(String($0)) }
    }

    @Test func caseAndPunctuationAndDiacriticsFold() {
        #expect(spoken("\"Hello,") == ["hello"])
        #expect(spoken("Tomás") == ["tomas"])
        #expect(spoken("CAFÉ!") == ["cafe"])
        #expect(spoken("(and") == ["and"])
    }

    @Test(arguments: [
        ("$39,", ["thirty", "nine", "dollars"]),
        ("$1", ["one", "dollar"]),
        ("$39.99", ["thirty", "nine", "ninety", "nine"]),
        ("$0.99", ["ninety", "nine", "cents"]),
        ("$2.1M", ["two", "point", "one", "million", "dollars"]),
        ("$5k", ["five", "thousand", "dollars"]),
        ("€20", ["twenty", "euros"]),
        ("40%", ["forty", "percent"]),
        ("4.5%", ["four", "point", "five", "percent"]),
        ("1,000,000", ["one", "million"]),
        ("0.05", ["zero", "point", "zero", "five"]),
    ])
    func currencyAndNumbers(text: String, expected: [String]) {
        #expect(spoken(text) == expected)
    }

    @Test(arguments: [
        ("2024", ["twenty", "twenty", "four"]),
        ("1999", ["nineteen", "ninety", "nine"]),
        ("2005", ["two", "thousand", "five"]),
        ("1900", ["nineteen", "hundred"]),
        ("1990s", ["nineteen", "nineties"]),
        ("'90s", ["nineties"]),
        ("1st", ["first"]),
        ("2nd", ["second"]),
        ("3rd", ["third"]),
        ("21st", ["twenty", "first"]),
        ("12th", ["twelfth"]),
        ("3:30", ["three", "thirty"]),
        ("9:05", ["nine", "oh", "five"]),
        ("10:00", ["ten"]),
        ("3pm", ["three", "p", "m"]),
        ("3:30 PM", ["three", "thirty", "p", "m"]),
        ("Q2", ["q", "two"]),
    ])
    func yearsOrdinalsAndTimes(text: String, expected: [String]) {
        #expect(spoken(text) == expected)
    }

    @Test func digitsAndWordsNormaliseAlike() {
        #expect(spoken("39") == spoken("thirty-nine"))
        #expect(spoken("$39") == spoken("thirty nine dollars"))
        #expect(spoken("3rd") == spoken("third"))
        #expect(spoken("40%") == spoken("forty percent"))
        #expect(spoken("2,400") == spoken("2400"))
    }

    @Test(arguments: [
        ("don't", "do not"), ("don\u{2019}t", "do not"), ("can't", "can not"), ("cannot", "can not"),
        ("won't", "will not"), ("we're", "we are"), ("I'm", "I am"), ("they'll", "they will"),
        ("it's", "it is"), ("dont", "do not"), ("I'd", "I would"),
    ])
    func contractionsMatchTheirExpansions(contracted: String, expanded: String) {
        #expect(spoken(contracted) == spoken(expanded))
    }

    @Test func abbreviationsSymbolsAndHyphens() {
        #expect(spoken("Dr.") == ["doctor"])
        #expect(spoken("Dr") == spoken("Dr."))
        #expect(spoken("e.g.,") == ["for", "example"])
        #expect(spoken("Q&A") == ["q", "and", "a"])
        #expect(spoken("&") == ["and"])
        #expect(spoken("self-serve") == ["self", "serve"])
        #expect(spoken("twenty-five") == ["twenty", "five"])
        #expect(spoken("vs.") == ["versus"])
    }

    @Test func fillersVanish() {
        #expect(spoken("um, uh... erm") == [])
        #expect(spoken("so um yes") == ["so", "yes"])
    }

    @Test func otherLanguagesOnlyFold() {
        let german = SpokenForm(locale: Locale(identifier: "de_DE"))
        #expect(german.tokens("Größe,") == ["große"])
        #expect(german.tokens("39") == ["39"])
    }
}
