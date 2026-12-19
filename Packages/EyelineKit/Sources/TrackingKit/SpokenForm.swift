import Foundation

/// Maps a display word or a raw recogniser word to the canonical spoken tokens that both sides are
/// compared in: lowercase words with numbers, currency, symbols, abbreviations and contractions
/// written out. "$39," and "39 dollars" both become `thirty nine dollars`, and "don't" and "do not"
/// both become `do not`.
struct SpokenForm: Sendable {
    /// Number, abbreviation and contraction rules are English. Other languages only fold case,
    /// diacritics and punctuation.
    let expandsEnglish: Bool

    init(locale: Locale) {
        expandsEnglish = (locale.language.languageCode?.identifier ?? "en") == "en"
    }

    func tokens(_ raw: String) -> [String] {
        var out: [String] = []
        var cleaned = Self.unifyPunctuation(raw)
        if cleaned.count > 1, cleaned.contains("&") {
            cleaned = cleaned.replacingOccurrences(of: "&", with: " & ")
        }
        for piece in cleaned.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "/" }) {
            appendPiece(String(piece), into: &out)
        }
        return out
    }

    private static func unifyPunctuation(_ raw: String) -> String {
        var s = raw.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        if s.contains(where: { "\u{2018}\u{2019}\u{02BC}\u{2014}\u{2013}\u{2026}".contains($0) }) {
            s = s.replacingOccurrences(of: "\u{2018}", with: "'")
                .replacingOccurrences(of: "\u{2019}", with: "'")
                .replacingOccurrences(of: "\u{02BC}", with: "'")
                .replacingOccurrences(of: "\u{2014}", with: " ")
                .replacingOccurrences(of: "\u{2013}", with: " ")
                .replacingOccurrences(of: "\u{2026}", with: " ")
        }
        return s
    }

    private func appendPiece(_ piece: String, into out: inout [String]) {
        let core = Self.trimEdges(piece)
        guard !core.isEmpty else { return }
        guard expandsEnglish else {
            let plain = Self.lettersAndDigits(core.lowercased())
            if !plain.isEmpty { out.append(plain) }
            return
        }
        if core == "AM" || core == "PM" {
            out.append(contentsOf: [core == "AM" ? "a" : "p", "m"])
            return
        }
        let lower = core.lowercased()
        if let expansion = Self.abbreviations[lower] {
            out.append(contentsOf: expansion)
            return
        }
        let bare = lower.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !bare.isEmpty else { return }
        if let expansion = Self.symbols[bare] {
            out.append(contentsOf: expansion)
            return
        }
        if let number = NumberWords.expand(bare) {
            out.append(contentsOf: number)
            return
        }
        if bare.contains("'") {
            appendContraction(bare, into: &out)
            return
        }
        appendWord(Self.lettersAndDigits(bare), into: &out)
    }

    private func appendContraction(_ word: String, into out: inout [String]) {
        if let whole = Self.wholeContractions[word] {
            out.append(contentsOf: whole)
            return
        }
        for (suffix, expansion) in Self.contractionSuffixes where word.hasSuffix(suffix) {
            let stem = String(word.dropLast(suffix.count))
            appendWord(Self.lettersAndDigits(stem), into: &out)
            out.append(expansion)
            return
        }
        appendWord(Self.lettersAndDigits(word), into: &out)
    }

    private func appendWord(_ word: String, into out: inout [String]) {
        guard !word.isEmpty, !Self.fillers.contains(word) else { return }
        if let whole = Self.wholeContractions[word] {
            out.append(contentsOf: whole)
            return
        }
        if word.contains(where: \.isNumber), word.contains(where: \.isLetter) {
            appendMixedRuns(word, into: &out)
            return
        }
        if word.allSatisfy(\.isNumber), let digits = NumberWords.expand(word) {
            out.append(contentsOf: digits)
            return
        }
        out.append(word)
    }

    /// "b2b" -> b two b, "q3" -> q three: speakers say the letters and the number separately.
    private func appendMixedRuns(_ word: String, into out: inout [String]) {
        var run = ""
        var runIsDigits = false
        func flush() {
            guard !run.isEmpty else { return }
            if runIsDigits, let n = NumberWords.expand(run) {
                out.append(contentsOf: n)
            } else {
                out.append(run)
            }
            run = ""
        }
        for ch in word {
            let isDigit = ch.isNumber
            if !run.isEmpty, isDigit != runIsDigits { flush() }
            runIsDigits = isDigit
            run.append(ch)
        }
        flush()
    }

    private static let edgeKeep = CharacterSet(charactersIn: "$€£¥#%&+=@")
    private static let edgeTrim = CharacterSet.alphanumerics.union(edgeKeep).union(CharacterSet(charactersIn: ".'")).inverted

    private static func trimEdges(_ piece: String) -> String {
        var s = piece.trimmingCharacters(in: edgeTrim)
        while s.hasPrefix("'") { s.removeFirst() }
        while s.hasSuffix("'") { s.removeLast() }
        return s.trimmingCharacters(in: edgeTrim)
    }

    private static func lettersAndDigits(_ s: String) -> String {
        String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private static let fillers: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "erm", "er", "ah", "hmm", "hm", "mm", "mhm"]

    private static let symbols: [String: [String]] = [
        "&": ["and"], "+": ["plus"], "=": ["equals"], "@": ["at"], "%": ["percent"], "#": ["number"],
    ]

    private static let abbreviations: [String: [String]] = [
        "e.g.": ["for", "example"], "e.g": ["for", "example"],
        "i.e.": ["that", "is"], "i.e": ["that", "is"],
        "etc.": ["et", "cetera"], "etc": ["et", "cetera"],
        "vs.": ["versus"], "vs": ["versus"],
        "dr.": ["doctor"], "mr.": ["mister"], "mrs.": ["missus"], "ms.": ["miz"],
        "dr": ["doctor"], "mr": ["mister"], "mrs": ["missus"],
        "jr.": ["junior"], "sr.": ["senior"], "approx.": ["approximately"], "dept.": ["department"],
        "a.m.": ["a", "m"], "p.m.": ["p", "m"],
    ]

    private static let wholeContractions: [String: [String]] = [
        "won't": ["will", "not"], "can't": ["can", "not"], "shan't": ["shall", "not"], "ain't": ["is", "not"],
        "cannot": ["can", "not"], "gonna": ["going", "to"], "wanna": ["want", "to"], "gotta": ["got", "to"],
        "kinda": ["kind", "of"], "ok": ["okay"],
        "dont": ["do", "not"], "doesnt": ["does", "not"], "didnt": ["did", "not"], "isnt": ["is", "not"],
        "arent": ["are", "not"], "wasnt": ["was", "not"], "werent": ["were", "not"], "havent": ["have", "not"],
        "hasnt": ["has", "not"], "hadnt": ["had", "not"], "wouldnt": ["would", "not"],
        "couldnt": ["could", "not"], "shouldnt": ["should", "not"], "cant": ["can", "not"],
        "im": ["i", "am"], "ive": ["i", "have"], "youre": ["you", "are"], "theyre": ["they", "are"],
        "youve": ["you", "have"], "weve": ["we", "have"], "theyve": ["they", "have"],
        "youll": ["you", "will"], "theyll": ["they", "will"], "thats": ["that", "is"],
    ]

    private static let contractionSuffixes: [(String, String)] = [
        ("n't", "not"), ("'re", "are"), ("'m", "am"), ("'ll", "will"), ("'ve", "have"), ("'d", "would"), ("'s", "is"),
    ]
}

/// English number reading: cardinals, ordinals, decimals, years, times, currency and percentages.
enum NumberWords {
    /// Spoken tokens for a lowercase piece that is a number in any supported shape, or nil.
    static func expand(_ s: String) -> [String]? {
        guard let first = s.first, first.isNumber || "$€£¥#".contains(first) else { return nil }
        if let currency = currencyNames[first] {
            return expandCurrency(String(s.dropFirst()), unit: currency)
        }
        if first == "#" {
            guard let n = expand(String(s.dropFirst())) else { return nil }
            return ["number"] + n
        }
        if let time = expandTime(s) { return time }

        let (body, suffix) = splitNumericBody(s)
        guard !body.isEmpty, let value = NumericValue(body) else { return nil }
        switch suffix {
        case "": return value.reading(asYear: true)
        case "%": return value.reading(asYear: false) + ["percent"]
        case "st", "nd", "rd", "th":
            guard case .integer(let n) = value else { return nil }
            return ordinal(n)
        case "s":
            guard case .integer = value else { return nil }
            var words = value.reading(asYear: true)
            words[words.count - 1] = plural(words[words.count - 1])
            return words
        case "k": return value.reading(asYear: false) + ["thousand"]
        case "m", "mm", "mn": return value.reading(asYear: false) + ["million"]
        case "b", "bn": return value.reading(asYear: false) + ["billion"]
        case "am", "pm": return value.reading(asYear: false) + [String(suffix.first!), "m"]
        case "x": return value.reading(asYear: false) + ["x"]
        default: return nil
        }
    }

    private static let currencyNames: [Character: (one: String, many: String)] = [
        "$": ("dollar", "dollars"), "€": ("euro", "euros"), "£": ("pound", "pounds"), "¥": ("yen", "yen"),
    ]

    private static func expandCurrency(_ rest: String, unit: (one: String, many: String)) -> [String]? {
        let (body, suffix) = splitNumericBody(rest)
        guard let value = NumericValue(body) else { return nil }
        let magnitude: String? = switch suffix {
        case "": nil
        case "k": "thousand"
        case "m", "mm", "mn": "million"
        case "b", "bn": "billion"
        default: "?"
        }
        if magnitude == "?" { return nil }
        if let magnitude {
            return value.reading(asYear: false) + [magnitude, unit.many]
        }
        switch value {
        case .integer(let n):
            return cardinal(n) + [n == 1 ? unit.one : unit.many]
        case .decimal(let whole, let fraction):
            // Prices are read "thirty-nine ninety-nine"; "$0.99" is "ninety-nine cents".
            guard fraction.count == 2, let cents = Int(fraction) else {
                return value.reading(asYear: false) + [unit.many]
            }
            if whole == 0 { return cardinal(cents) + ["cents"] }
            if cents == 0 { return cardinal(whole) + [whole == 1 ? unit.one : unit.many] }
            return cardinal(whole) + cardinal(cents)
        }
    }

    private static func expandTime(_ s: String) -> [String]? {
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let hourPart = s[..<colon]
        let after = s[s.index(after: colon)...]
        let minutePart = after.prefix(while: \.isNumber)
        let suffix = after.dropFirst(minutePart.count)
        guard (1...2).contains(hourPart.count), minutePart.count == 2,
              let hour = Int(hourPart), let minute = Int(minutePart), hour <= 24, minute < 60,
              suffix.isEmpty || suffix == "am" || suffix == "pm" else { return nil }
        var words = cardinal(hour)
        if minute > 0 {
            words += minute < 10 ? ["oh"] + cardinal(minute) : cardinal(minute)
        }
        if !suffix.isEmpty { words += [String(suffix.first!), "m"] }
        return words
    }

    private static func splitNumericBody(_ s: String) -> (body: String, suffix: String) {
        let body = s.prefix(while: { $0.isNumber || $0 == "," || $0 == "." })
        var trimmedBody = String(body)
        while trimmedBody.hasSuffix(".") || trimmedBody.hasSuffix(",") { trimmedBody.removeLast() }
        let suffix = String(s.dropFirst(trimmedBody.count))
        return (trimmedBody, suffix)
    }

    enum NumericValue {
        case integer(Int)
        case decimal(whole: Int, fraction: String)

        init?(_ body: String) {
            let parts = body.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 2, let wholeText = parts.first, !wholeText.isEmpty || parts.count == 2 else { return nil }
            let groups = wholeText.split(separator: ",", omittingEmptySubsequences: false)
            if groups.count > 1 {
                guard groups.dropFirst().allSatisfy({ $0.count == 3 }), let head = groups.first, (1...3).contains(head.count) else {
                    return nil
                }
            }
            let digits = groups.joined()
            guard digits.count <= 15, digits.allSatisfy(\.isNumber), let whole = Int(digits.isEmpty ? "0" : digits) else {
                return nil
            }
            if parts.count == 2 {
                let fraction = String(parts[1])
                guard !fraction.isEmpty, fraction.allSatisfy(\.isNumber) else { return nil }
                self = .decimal(whole: whole, fraction: fraction)
            } else {
                self = .integer(whole)
            }
        }

        func reading(asYear: Bool) -> [String] {
            switch self {
            case .integer(let n):
                return asYear ? NumberWords.yearOrCardinal(n) : NumberWords.cardinal(n)
            case .decimal(let whole, let fraction):
                return NumberWords.cardinal(whole) + ["point"] + fraction.map { NumberWords.ones[Int(String($0))!] }
            }
        }
    }

    /// Four-digit values from 1100 to 2099 are read as years ("nineteen ninety-nine", "twenty twenty-four").
    /// Recognisers write spoken years as digits, and "fifteen hundred" is also how people say 1500 of anything.
    static func yearOrCardinal(_ n: Int) -> [String] {
        guard (1100...2099).contains(n), !(2000...2009).contains(n) else { return cardinal(n) }
        let high = n / 100, low = n % 100
        if low == 0 { return cardinal(high) + ["hundred"] }
        return cardinal(high) + (low < 10 ? ["oh"] + cardinal(low) : cardinal(low))
    }

    static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                       "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    static func cardinal(_ n: Int) -> [String] {
        if n < 20 { return [ones[n]] }
        if n < 100 { return [tens[n / 10]] + (n % 10 == 0 ? [] : [ones[n % 10]]) }
        if n < 1000 { return [ones[n / 100], "hundred"] + (n % 100 == 0 ? [] : cardinal(n % 100)) }
        for (scale, name) in [(1_000_000_000_000, "trillion"), (1_000_000_000, "billion"), (1_000_000, "million"), (1000, "thousand")] where n >= scale {
            return cardinal(n / scale) + [name] + (n % scale == 0 ? [] : cardinal(n % scale))
        }
        return [String(n)]
    }

    static func ordinal(_ n: Int) -> [String] {
        var words = cardinal(n)
        let last = words[words.count - 1]
        let irregular = ["one": "first", "two": "second", "three": "third", "five": "fifth",
                         "eight": "eighth", "nine": "ninth", "twelve": "twelfth"]
        if let word = irregular[last] {
            words[words.count - 1] = word
        } else if last.hasSuffix("y") {
            words[words.count - 1] = String(last.dropLast()) + "ieth"
        } else {
            words[words.count - 1] = last + "th"
        }
        return words
    }

    private static func plural(_ word: String) -> String {
        word.hasSuffix("y") ? String(word.dropLast()) + "ies" : word + "s"
    }
}
