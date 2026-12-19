/// A place elsewhere in the script that the most recent speech matches.
struct Relocation: Equatable {
    /// Token cursor just after the last matched script token.
    var target: Int
    /// Distinct script words matched.
    var words: Int
    var weight: Double
    var section: Int
    /// Heard positions of the first and last matched tokens; earlier speech belongs to the old place.
    var heardStart: Int
    var heardEnd: Int
    var matchedTokens: Int
    /// No other place in the script matches as many words of this speech.
    var unique: Bool
    /// Recogniser errors skipped over inside the run.
    var errors: Int
}

/// Finds every place in the script where the newest heard words occur as a near-consecutive run.
///
/// Uses the script's token index: the rarest of the last few heard tokens seeds a lookup, and each
/// posting is extended in both directions along the diagonal, tolerating a few recogniser errors. Only
/// runs that reach the newest heard words count, because the speaker is where they are now, not where
/// they were a sentence ago.
enum RelocationSearch {
    /// Seeds come from the last four heard tokens: one recent error must not hide the run.
    private static let seedSpan = 4
    /// Two seeds, so that a misheard rare word does not hide the run either.
    private static let seedCount = 2
    /// A token posted more than this often ("the", "you") is no seed; runs made only of such words never
    /// carry enough weight to move the prompter, so skipping them loses nothing.
    private static let maxPostings = 64

    /// `tentative` is the word still being recognised. It can lengthen a run that already reaches the
    /// newest settled word, when it matches the next script word in full, but never starts one.
    static func candidates(
        heard: [Int32],
        firstPosition: Int,
        tentative: [Int32],
        script: PreparedScript,
        maxErrors: Int,
        matcher: inout WordMatcher
    ) -> [Relocation] {
        let m = heard.count
        guard m >= 2 else { return [] }
        let seeds = (max(0, m - seedSpan)..<m)
            .filter { matcher.isScriptWord(heard[$0]) && script.postings[Int(heard[$0])].count <= maxPostings }
            .sorted { script.vocabulary.counts[Int(heard[$0])] < script.vocabulary.counts[Int(heard[$1])] }
            .prefix(seedCount)

        var byTarget: [Int: Relocation] = [:]
        for seed in seeds {
            for posting in script.postings[Int(heard[seed])] {
                var run = extend(heard: heard, seed: seed, posting: Int(posting), script: script, maxErrors: maxErrors, matcher: &matcher)
                guard run.lastHeard >= m - 2 else { continue }
                if run.lastHeard == m - 1 {
                    for id in tentative {
                        let next = run.lastScript + 1
                        guard next < script.tokenCount, matcher.match(id, script.tokens[next]) != .none else { break }
                        run.matched.append((m, next))
                        run.lastScript = next
                    }
                }
                var words = 0
                var weight = 0.0
                var currentWord = -1
                var currentWeight: Float = 0
                for (_, position) in run.matched {
                    let word = Int(script.tokenWord[position])
                    if word != currentWord {
                        weight += Double(currentWeight)
                        words += 1
                        currentWord = word
                        currentWeight = 0
                    }
                    currentWeight = max(currentWeight, script.vocabulary.weights[Int(script.tokens[position])])
                }
                weight += Double(currentWeight)
                let candidate = Relocation(
                    target: run.lastScript + 1,
                    words: words,
                    weight: weight,
                    section: script.section(ofToken: run.lastScript),
                    heardStart: firstPosition + run.matched[0].heard,
                    heardEnd: firstPosition + run.matched[run.matched.count - 1].heard,
                    matchedTokens: run.matched.count,
                    unique: false,
                    errors: run.errors
                )
                if let existing = byTarget[candidate.target], existing.words >= candidate.words { continue }
                byTarget[candidate.target] = candidate
            }
        }

        var found = Array(byTarget.values)
        let most = found.map(\.words).max() ?? 0
        if found.count(where: { $0.words == most }) == 1, let best = found.firstIndex(where: { $0.words == most }) {
            found[best].unique = true
        }
        return found
    }

    private struct Run {
        var lastHeard: Int
        var lastScript: Int
        /// Matched (heard index, script position) pairs in ascending order.
        var matched: [(heard: Int, script: Int)]
        var errors: Int
    }

    private static func extend(
        heard: [Int32],
        seed: Int,
        posting: Int,
        script: PreparedScript,
        maxErrors: Int,
        matcher: inout WordMatcher
    ) -> Run {
        let tokens = script.tokens
        func matches(_ k: Int, _ q: Int) -> Bool {
            k >= 0 && k < heard.count && q >= 0 && q < tokens.count && matcher.match(heard[k], tokens[q]) != .none
        }

        var forward: [(heard: Int, script: Int)] = []
        var lastHeard = seed, lastScript = posting
        var spent = 0, committed = 0
        var k = seed + 1, q = posting + 1
        while k < heard.count, q < tokens.count {
            if matches(k, q) {
                forward.append((k, q))
                lastHeard = k
                lastScript = q
                committed = spent
                k += 1
                q += 1
            } else if spent < maxErrors {
                spent += 1
                if matches(k + 1, q) { k += 1 } else if matches(k, q + 1) { q += 1 } else { k += 1; q += 1 }
            } else {
                break
            }
        }

        var backward: [(heard: Int, script: Int)] = []
        spent = committed
        var errors = committed
        k = seed - 1
        q = posting - 1
        while k >= 0, q >= 0 {
            if matches(k, q) {
                backward.append((k, q))
                errors = spent
                k -= 1
                q -= 1
            } else if spent < maxErrors {
                spent += 1
                if matches(k - 1, q) { k -= 1 } else if matches(k, q - 1) { q -= 1 } else { k -= 1; q -= 1 }
            } else {
                break
            }
        }

        return Run(lastHeard: lastHeard, lastScript: lastScript,
                   matched: backward.reversed() + [(seed, posting)] + forward, errors: errors)
    }
}
