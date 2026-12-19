import Foundation

/// Where a speaker should be to finish a script in its target time, and how far ahead or behind they are.
/// Only spoken words count: headings and cues take no time to read.
public struct ReadingSchedule: Sendable, Equatable {
    public let target: TimeInterval
    /// Spoken words before each token, with one extra entry for the end.
    private let wordsBefore: [Int]

    public init(tokens: [ScriptToken], target: TimeInterval) {
        self.target = target
        var counts = [0]
        counts.reserveCapacity(tokens.count + 1)
        for token in tokens { counts.append(counts[counts.count - 1] + (token.kind == .spoken ? 1 : 0)) }
        wordsBefore = counts
    }

    public var totalWords: Int { wordsBefore[wordsBefore.count - 1] }
    private var wordsPerSecond: Double { Double(totalWords) / max(target, 1) }

    public func wordsRead(at position: Double) -> Int {
        wordsBefore[min(max(Int(position), 0), wordsBefore.count - 1)]
    }

    /// Seconds the prompter must have played before ahead or behind means anything. Before that, a jump or an open
    /// at a later section would read as far ahead before the speaker has said a word.
    public static let leadAfter: TimeInterval = 5

    /// Seconds ahead of schedule at `position` after `elapsed` seconds of playing. Negative when behind. Nil until
    /// `leadAfter` seconds have elapsed.
    public func lead(position: Double, elapsed: TimeInterval) -> TimeInterval? {
        guard elapsed >= Self.leadAfter else { return nil }
        guard totalWords > 0 else { return 0 }
        return Double(wordsRead(at: position)) / wordsPerSecond - elapsed
    }

    /// The token the speaker should have reached by now, for a mark on the progress line.
    public func expectedPosition(elapsed: TimeInterval) -> Int {
        let words = Int((min(elapsed, target) * wordsPerSecond).rounded(.down))
        var low = 0
        var high = wordsBefore.count - 1
        while low < high {
            let middle = (low + high) / 2
            if wordsBefore[middle] < words { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
