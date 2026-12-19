/// How well a heard token matches a script token.
enum WordMatch: Int8 {
    case none = 0
    /// Same stem, one a prefix of the other, or a small spelling difference: what recogniser errors on a
    /// correctly spoken word look like ("launched" heard as "launch", "revenue" as "revenues").
    case fuzzy = 1
    case exact = 2
}

/// Compares heard tokens with script tokens, caching each pair because the same heard words are
/// compared against the same window of script words on every update.
struct WordMatcher: Sendable {
    let vocabulary: Vocabulary
    /// Spellings of heard words that are not in the script. Ids stay valid for the life of the matcher,
    /// because heard words keep them; the first entry is empty and stands for any word past the cap.
    private var extraBytes: [[UInt8]] = [[]]
    private var extraIDs: [String: Int32] = [:]
    private var cache: [UInt64: WordMatch] = [:]
    /// Distinct off-script words remembered by spelling, about an hour of ad-libbing; later ones still
    /// count as mismatches, just never as fuzzy matches.
    private static let extraCapacity = 50_000

    init(vocabulary: Vocabulary) {
        self.vocabulary = vocabulary
    }

    /// Script vocabulary ids for words in the script; ids past the vocabulary for words that are not.
    mutating func id(for key: String) -> Int32 {
        if let id = vocabulary.id(of: key) { return id }
        if let id = extraIDs[key] { return id }
        guard extraBytes.count < Self.extraCapacity else { return Int32(vocabulary.keys.count) }
        let id = Int32(vocabulary.keys.count + extraBytes.count)
        extraIDs[key] = id
        extraBytes.append(Array(key.utf8))
        return id
    }

    func isScriptWord(_ id: Int32) -> Bool {
        Int(id) < vocabulary.keys.count
    }

    mutating func match(_ heard: Int32, _ script: Int32) -> WordMatch {
        if heard == script { return .exact }
        let key = UInt64(UInt32(bitPattern: heard)) << 32 | UInt64(UInt32(bitPattern: script))
        if let cached = cache[key] { return cached }
        let result = Self.fuzzy(bytes(of: heard), vocabulary.bytes[Int(script)])
        if cache.count >= 500_000 { cache.removeAll(keepingCapacity: true) }
        cache[key] = result
        return result
    }

    /// A word still being recognised ("Pat" for "Patel", "cost" for "costs").
    func isPartial(_ heard: Int32, of script: Int32) -> Bool {
        let a = bytes(of: heard), b = vocabulary.bytes[Int(script)]
        return a.count >= 2 && a.count < b.count && b.starts(with: a)
    }

    private func bytes(of id: Int32) -> [UInt8] {
        let index = Int(id)
        return index < vocabulary.keys.count ? vocabulary.bytes[index] : extraBytes[index - vocabulary.keys.count]
    }

    /// Words shorter than four letters must match exactly: "a", "an", "and", "in" are too easily confused.
    /// From four letters, a shared stem, a prefix within four letters, or one edit is a match; from eight, two edits.
    static func fuzzy(_ a: [UInt8], _ b: [UInt8]) -> WordMatch {
        let shorter = min(a.count, b.count)
        guard shorter >= 4 else { return .none }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        if long.count - short.count <= 4, long.starts(with: short) { return .fuzzy }
        if stem(a) == stem(b) { return .fuzzy }
        return editDistance(a, b, limit: shorter >= 8 ? 2 : 1) ? .fuzzy : .none
    }

    private static let suffixes: [[UInt8]] = ["ing", "ed", "es", "s", "ly", "er", "d"].map { Array($0.utf8) }

    private static func stem(_ word: [UInt8]) -> ArraySlice<UInt8> {
        for suffix in suffixes where word.count - suffix.count >= 4 && word.ends(with: suffix) {
            return word.dropLast(suffix.count)
        }
        return word[...]
    }

    /// Whether the Levenshtein distance is at most `limit`, in a band of width `limit` around the diagonal.
    private static func editDistance(_ a: [UInt8], _ b: [UInt8], limit: Int) -> Bool {
        guard abs(a.count - b.count) <= limit else { return false }
        let n = a.count, m = b.count
        let big = limit + 1
        var previous = [Int](0...m)
        var current = [Int](repeating: big, count: m + 1)
        for i in 1...n {
            let low = max(1, i - limit), high = min(m, i + limit)
            current[0] = i
            if low > 1 { current[low - 1] = big }
            var rowMin = big
            for j in low...high {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                let value = min(previous[j - 1] + cost, previous[j] + 1, current[j - 1] + 1)
                current[j] = value
                rowMin = min(rowMin, value)
            }
            if high < m { current[high + 1] = big }
            guard rowMin <= limit else { return false }
            swap(&previous, &current)
        }
        return previous[m] <= limit
    }
}

private extension Array where Element == UInt8 {
    func ends(with suffix: [UInt8]) -> Bool {
        count >= suffix.count && self[(count - suffix.count)...].elementsEqual(suffix)
    }
}
