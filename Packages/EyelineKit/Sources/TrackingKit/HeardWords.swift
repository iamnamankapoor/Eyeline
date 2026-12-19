/// The recognised words so far as token ids, numbered by their position in the heard stream.
///
/// Finalised words are permanent. Volatile words replace each other on every update. The last volatile
/// word is usually still being spoken ("$3" on its way to "$39", "Pat" to "Patel"), so it is kept apart
/// as the tentative word: it may confirm progress at the expected spot but never counts as a mismatch or
/// as evidence for a move.
///
/// A recogniser that never finalises sends a hypothesis that grows for minutes, so an update is converted
/// from the first word that differs from the previous one, not from the start.
struct HeardWords: Sendable {
    private var finalized: [Int32] = []
    private var finalizedBase = 0
    private var volatile: [Int32] = []
    /// The volatile words before the tentative one, and the length of `volatile` after each.
    private var volatileWords: [String] = []
    private var volatileEnds: [Int] = []
    private(set) var tentative: [Int32] = []
    /// Heard positions below this belong to the past: speech from before a seek or before a jump.
    private(set) var barrier = 0
    private var tokenCache: [String: [String]] = [:]

    /// Number of heard tokens excluding the tentative word.
    var stableCount: Int { finalizedBase + finalized.count + volatile.count }

    enum Change {
        case none
        /// Only the word still being recognised changed.
        case tentative
        /// Settled words were added or revised: new evidence.
        case stable
    }

    mutating func apply(_ update: TranscriptUpdate, form: SpokenForm, matcher: inout WordMatcher) -> Change {
        let before = (count: stableCount, tail: stableTail(limit: 4).tokens, tentative: tentative)
        for word in update.finalized {
            finalized += ids(for: word, form: form, matcher: &matcher)
        }
        let words = update.volatile.dropLast()
        var same = 0
        while same < min(words.count, volatileWords.count), words[same] == volatileWords[same] { same += 1 }
        volatile.removeSubrange((same == 0 ? 0 : volatileEnds[same - 1])...)
        volatileWords.removeSubrange(same...)
        volatileEnds.removeSubrange(same...)
        for word in words[same...] {
            volatile += ids(for: word, form: form, matcher: &matcher)
            volatileWords.append(word)
            volatileEnds.append(volatile.count)
        }
        tentative = update.volatile.last.map { ids(for: $0, form: form, matcher: &matcher) } ?? []
        if finalized.count > 1024 {
            finalized.removeFirst(512)
            finalizedBase += 512
        }
        if before.count != stableCount || before.tail != stableTail(limit: 4).tokens { return .stable }
        return before.tentative != tentative ? .tentative : .none
    }

    /// The last `limit` stable tokens at or after the barrier, and the heard position of the first.
    func stableTail(limit: Int) -> (tokens: [Int32], firstPosition: Int) {
        let start = max(barrier, stableCount - limit)
        guard start < stableCount else { return ([], stableCount) }
        var tokens: [Int32] = []
        tokens.reserveCapacity(stableCount - start)
        for position in start..<stableCount {
            let local = position - finalizedBase
            tokens.append(local < finalized.count ? finalized[local] : volatile[local - finalized.count])
        }
        return (tokens, start)
    }

    /// Ignores everything heard so far, including words still on screen that will be finalised later.
    mutating func forgetAll() {
        barrier = stableCount + tentative.count
    }

    mutating func forget(before position: Int) {
        barrier = max(barrier, position)
    }

    private mutating func ids(for word: String, form: SpokenForm, matcher: inout WordMatcher) -> [Int32] {
        let keys: [String]
        if let cached = tokenCache[word] {
            keys = cached
        } else {
            keys = form.tokens(word)
            if tokenCache.count > 20_000 { tokenCache.removeAll(keepingCapacity: true) }
            tokenCache[word] = keys
        }
        return keys.map { matcher.id(for: $0) }
    }
}
