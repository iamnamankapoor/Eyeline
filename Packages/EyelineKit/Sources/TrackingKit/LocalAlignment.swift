/// Where the most recent speech sits in the script near the cursor.
///
/// Produced by a local (Smith-Waterman) alignment of the heard tail against a window around the cursor,
/// with the alignment forced to end at the newest heard token. Recogniser substitutions, dropped words
/// and inserted fillers each cost one point against two for an exact match, so an alignment survives a
/// few errors but not a stretch of unrelated talk.
struct LocalAlignment: Equatable {
    /// Script token position just after the last matched token.
    var end: Int
    /// Index in the heard tail of the last matched token.
    var lastHeard: Int
    /// Script position of the first match in the final segment: the stretch that matches with no two
    /// unmatched heard words in a row and no script gap wider than the bridge.
    var segmentStart: Int
    var segmentMatches: Int
    /// Evidence weight of the distinct words matched in the final segment.
    var segmentWeight: Double
    /// Heard tokens after the last match.
    var trailingUnmatched: Int
    /// Matches in the last unbroken run, and their weight.
    var finalRunMatches: Int
    var finalRunWeight: Double
    /// Script tokens skipped between the final run and the match before it in the segment.
    var finalRunGap: Int
    /// Heard tail indices the current place explains, anywhere on the alignment path.
    var matchedHeard: UInt64

    private static let exactScore: Int32 = 2
    private static let fuzzyScore: Int32 = 1
    private static let errorScore: Int32 = -1

    private enum Step: UInt8 { case start, match, mismatch, heardOnly, scriptOnly }

    /// Aligns `heard` against `window` and returns the best alignment whose end lies in `ends`, or nil when
    /// nothing in the window matches the recent speech.
    static func align(
        heard: [Int32],
        script: PreparedScript,
        window: Range<Int>,
        ends: ClosedRange<Int>,
        cursor: Int,
        maxBridge: Int,
        matcher: inout WordMatcher
    ) -> LocalAlignment? {
        let m = heard.count, n = window.count
        guard m > 0, n > 0 else { return nil }
        let columns = n + 1
        var score = [Int32](repeating: 0, count: (m + 1) * columns)
        var step = [Step](repeating: .start, count: (m + 1) * columns)

        for i in 1...m {
            let h = heard[i - 1]
            for j in 1...n {
                let kind = matcher.match(h, script.tokens[window.lowerBound + j - 1])
                let gain: Int32 = kind == .exact ? exactScore : kind == .fuzzy ? fuzzyScore : errorScore
                var best: Int32 = 0
                var from = Step.start
                let diagonal = score[(i - 1) * columns + j - 1] + gain
                if diagonal > best { best = diagonal; from = kind == .none ? .mismatch : .match }
                let up = score[(i - 1) * columns + j] + errorScore
                if up > best { best = up; from = .heardOnly }
                let left = score[i * columns + j - 1] + errorScore
                if left > best { best = left; from = .scriptOnly }
                score[i * columns + j] = best
                step[i * columns + j] = from
            }
        }

        var bestColumn = -1
        var bestScore: Int32 = 0
        let lowEnd = max(ends.lowerBound, window.lowerBound + 1), highEnd = min(ends.upperBound, window.upperBound)
        if lowEnd <= highEnd {
            for position in lowEnd...highEnd {
                let j = position - window.lowerBound
                let value = score[m * columns + j]
                let better = value > bestScore
                    || (value == bestScore && value > 0 && abs(position - cursor) < abs(bestColumn + window.lowerBound - cursor))
                if better {
                    bestScore = value
                    bestColumn = j
                }
            }
        }
        guard bestColumn > 0 else { return nil }

        var result = LocalAlignment(end: -1, lastHeard: -1, segmentStart: -1, segmentMatches: 0, segmentWeight: 0, trailingUnmatched: 0,
                                    finalRunMatches: 0, finalRunWeight: 0, finalRunGap: 0, matchedHeard: 0)
        var inFinalRun = true
        var segmentOpen = true
        var i = m, j = bestColumn
        var unmatchedRun = 0, gapRun = 0
        var lastWord = -1
        walk: while i > 0, j > 0 {
            let position = window.lowerBound + j - 1
            switch step[i * columns + j] {
            case .start:
                break walk
            case .match:
                if i - 1 < 64 { result.matchedHeard |= 1 << UInt64(i - 1) }
                if result.end < 0 {
                    result.end = position + 1
                    result.lastHeard = i - 1
                }
                if segmentOpen {
                    result.segmentStart = position
                    result.segmentMatches += 1
                    if inFinalRun {
                        result.finalRunMatches += 1
                    } else if result.finalRunGap == 0, gapRun > 0 {
                        result.finalRunGap = gapRun
                    }
                    let word = Int(script.tokenWord[position])
                    if word != lastWord {
                        let weight = Double(script.vocabulary.weights[Int(script.tokens[position])])
                        result.segmentWeight += weight
                        if inFinalRun { result.finalRunWeight += weight }
                        lastWord = word
                    }
                }
                unmatchedRun = 0
                gapRun = 0
                i -= 1
                j -= 1
            case .mismatch:
                if result.end < 0 {
                    result.trailingUnmatched += 1
                } else {
                    inFinalRun = false
                    unmatchedRun += 1
                    gapRun += 1
                    if unmatchedRun >= 2 || gapRun > maxBridge { segmentOpen = false }
                }
                i -= 1
                j -= 1
            case .heardOnly:
                if result.end < 0 {
                    result.trailingUnmatched += 1
                } else {
                    inFinalRun = false
                    unmatchedRun += 1
                    if unmatchedRun >= 2 { segmentOpen = false }
                }
                i -= 1
            case .scriptOnly:
                if result.end >= 0 {
                    inFinalRun = false
                    gapRun += 1
                    if gapRun > maxBridge { segmentOpen = false }
                }
                j -= 1
            }
        }
        return result.end >= 0 ? result : nil
    }
}
