import Foundation

/// A script turned into the spoken-token sequence the tracker aligns against.
///
/// Every spoken display word expands to zero or more tokens ("$39," -> `thirty nine dollars`);
/// unspoken words expand to none, so the tracker steps over them without seeing them.
public struct PreparedScript: Sendable {
    public let words: [ScriptWord]
    public let locale: Locale

    let spokenForm: SpokenForm
    let vocabulary: Vocabulary
    /// Vocabulary id of each token, in reading order.
    let tokens: [Int32]
    /// Display word index of each token.
    let tokenWord: [Int32]
    /// For each display word index `i` in `0...words.count`, the first token belonging to a word at or after `i`.
    let tokenStart: [Int32]
    /// Token positions of each vocabulary id: the index used to re-find the speaker anywhere in the script.
    let postings: [[Int32]]

    public init(words: [ScriptWord], locale: Locale = Locale(identifier: "en_US")) {
        self.words = words
        self.locale = locale
        let form = SpokenForm(locale: locale)
        spokenForm = form

        var builder = Vocabulary.Builder()
        var tokens: [Int32] = []
        var tokenWord: [Int32] = []
        var tokenStart: [Int32] = []
        tokenStart.reserveCapacity(words.count + 1)
        for (index, word) in words.enumerated() {
            tokenStart.append(Int32(tokens.count))
            guard word.isSpoken else { continue }
            for key in form.tokens(word.text) {
                tokens.append(builder.id(for: key))
                tokenWord.append(Int32(index))
            }
        }
        tokenStart.append(Int32(tokens.count))

        let vocabulary = builder.build(tokenCount: tokens.count)
        var postings = Array(repeating: [Int32](), count: vocabulary.keys.count)
        for (position, id) in tokens.enumerated() {
            postings[Int(id)].append(Int32(position))
        }
        self.vocabulary = vocabulary
        self.tokens = tokens
        self.tokenWord = tokenWord
        self.tokenStart = tokenStart
        self.postings = postings
    }

    var tokenCount: Int { tokens.count }

    /// The display position for a token cursor (the number of tokens already spoken).
    /// Mid-word (some tokens of "$39" spoken) the speaker is still on that word; otherwise they are on the
    /// word after the last one spoken, which may be an unspoken cue until the next spoken word is reached.
    func wordPosition(forCursor cursor: Int) -> Int {
        guard cursor > 0 else { return 0 }
        guard cursor <= tokens.count else { return words.count }
        let previous = Int(tokenWord[cursor - 1])
        if cursor < tokens.count, Int(tokenWord[cursor]) == previous { return previous }
        return previous + 1
    }

    func cursor(forWord wordIndex: Int) -> Int {
        Int(tokenStart[min(max(wordIndex, 0), words.count)])
    }

    func section(ofToken position: Int) -> Int {
        guard !tokens.isEmpty else { return 0 }
        return words[Int(tokenWord[min(max(position, 0), tokens.count - 1)])].section
    }

    /// Unusual words (names, jargon, long or rare tokens) in `words[from ..< from+span]`, for recogniser contextual hints.
    ///
    /// Ranked by how likely a recogniser is to miss them: names and acronyms first, then long words outside
    /// everyday vocabulary. Returned as displayed, without surrounding punctuation, each once.
    public func hints(from wordIndex: Int, span: Int, limit: Int) -> [String] {
        let start = min(max(wordIndex, 0), words.count)
        let end = min(words.count, start + max(span, 0))
        guard start < end, limit > 0 else { return [] }

        var scored: [(score: Int, index: Int, text: String)] = []
        var seen: Set<String> = []
        for index in start..<end where words[index].isSpoken {
            let text = words[index].text.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
            guard text.count >= 2, text.contains(where: \.isLetter), !seen.contains(text.lowercased()) else { continue }
            let keys = spokenForm.tokens(text)
            guard !keys.isEmpty else { continue }
            let rare = keys.contains { !CommonWords.everyday.contains($0) }
            let letters = text.filter(\.isLetter)
            let isAcronymOrCamel = letters.dropFirst().contains(where: \.isUppercase)
            let isCapitalised = text.first?.isUppercase == true
            let startsSentence = index == 0 || words[index - 1].section != words[index].section
                || !words[index - 1].isSpoken || words[index - 1].text.last.map { ".!?:".contains($0) } == true

            var score = 0
            if isAcronymOrCamel { score += 4 }
            if isCapitalised, !startsSentence, rare { score += 4 }
            if rare, letters.count >= 8 { score += 2 }
            guard score >= 2 else { continue }
            seen.insert(text.lowercased())
            scored.append((score, index, text))
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(limit)
            .map(\.text)
    }
}

/// Interned spoken tokens of one script with the per-token facts the matcher needs.
struct Vocabulary: Sendable {
    let keys: [String]
    let bytes: [[UInt8]]
    let ids: [String: Int32]
    /// Occurrences of each token in the script.
    let counts: [Int32]
    /// Evidence weight of each token when re-finding the speaker: 1 for specific words, 0.5 for function words,
    /// for one- and two-letter tokens (variable names, initials, spelled-out letters), and for words the script
    /// itself repeats so often that hearing one says little about where the speaker is.
    let weights: [Float]

    func id(of key: String) -> Int32? { ids[key] }

    struct Builder {
        private var keys: [String] = []
        private var ids: [String: Int32] = [:]
        private var counts: [Int32] = []

        mutating func id(for key: String) -> Int32 {
            if let id = ids[key] {
                counts[Int(id)] += 1
                return id
            }
            let id = Int32(keys.count)
            keys.append(key)
            ids[key] = id
            counts.append(1)
            return id
        }

        func build(tokenCount: Int) -> Vocabulary {
            // A word that makes up more than 1% of the script (and appears at least 6 times) is a topic word
            // like "revenue" in a finance talk: it shows up in ad-libs as often as in the script.
            let frequent = max(6, tokenCount / 100)
            let weights = keys.indices.map { index -> Float in
                CommonWords.function.contains(keys[index]) || keys[index].count <= 2 || Int(counts[index]) >= frequent ? 0.5 : 1
            }
            return Vocabulary(keys: keys, bytes: keys.map { Array($0.utf8) }, ids: ids, counts: counts, weights: weights)
        }
    }
}
