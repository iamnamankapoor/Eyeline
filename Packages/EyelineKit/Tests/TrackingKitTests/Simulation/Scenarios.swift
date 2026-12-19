import Foundation

/// Performance plans for the scenarios in the success-criteria table.
enum Scenarios {
    static func cleanRead(_ fixture: Fixture, _ rng: inout SplitMix64) -> PerformancePlan {
        PerformancePlan(actions: [.readUntil(wordIndex: fixture.words.count, wpm: rng.uniform(140...170))])
    }

    /// Read a few sentences, talk off-script for `seconds`, then resume where they stopped.
    static func adLib(_ fixture: Fixture, seconds: Double, _ rng: inout SplitMix64) -> PerformancePlan {
        let wpm = rng.uniform(140...170)
        let start = rng.pick(Array(fixture.paragraphStarts.dropLast(3)))
        let pauseAt = fixture.sentenceStarts.first { $0 >= start + rng.int(30..<70) } ?? fixture.words.count
        return PerformancePlan(startWord: start, actions: [
            .readUntil(wordIndex: pauseAt, wpm: wpm),
            .adLib(seconds: seconds, wpm: wpm),
            .read(words: 60, wpm: wpm),
        ])
    }

    /// Finish a paragraph, skip the next one, and carry on reading the one after.
    static func skipParagraph(_ fixture: Fixture, _ rng: inout SplitMix64) -> PerformancePlan {
        let wpm = rng.uniform(140...170)
        let p = rng.int(0..<(fixture.paragraphStarts.count - 3))
        return PerformancePlan(startWord: fixture.paragraphStarts[p], actions: [
            .readUntil(wordIndex: fixture.paragraphStarts[p + 1], wpm: wpm),
            .skip(to: fixture.paragraphStarts[p + 2]),
            .read(words: 60, wpm: wpm),
        ])
    }

    /// Read a couple of sentences, then go back and say the last one again.
    static func repeatSentence(_ fixture: Fixture, _ rng: inout SplitMix64) -> PerformancePlan {
        let wpm = rng.uniform(140...170)
        let start = rng.pick(Array(fixture.paragraphStarts.dropLast(2)))
        let stopAt = fixture.sentenceStarts.first { $0 >= start + rng.int(25..<50) } ?? fixture.words.count
        return PerformancePlan(startWord: start, actions: [
            .readUntil(wordIndex: stopAt, wpm: wpm),
            .repeatSentence,
            .read(words: 40, wpm: wpm),
        ])
    }

    /// The whole script with the disruptions real deliveries have, at paragraph and sentence boundaries:
    /// ad-libs of 5 to 30 seconds, skipped paragraphs, repeated sentences and pauses.
    static func mixed(_ fixture: Fixture, _ rng: inout SplitMix64) -> PerformancePlan {
        let wpm = rng.uniform(135...175)
        var actions: [PerformanceAction] = []
        var p = 0
        let starts = fixture.paragraphStarts
        while p < starts.count {
            let end = p + 1 < starts.count ? starts[p + 1] : fixture.words.count
            if rng.chance(0.25), let middle = fixture.sentenceStarts.first(where: { $0 > starts[p] + 15 && $0 < end - 10 }) {
                actions.append(.readUntil(wordIndex: middle, wpm: wpm))
                actions.append(.adLib(seconds: rng.uniform(5...20), wpm: wpm))
            }
            actions.append(.readUntil(wordIndex: end, wpm: wpm))
            let roll = rng.unit()
            if roll < 0.15 {
                actions.append(.adLib(seconds: rng.uniform(5...30), wpm: wpm))
            } else if roll < 0.25, p + 2 < starts.count {
                actions.append(.skip(to: starts[p + 2]))
                p += 1
            } else if roll < 0.35 {
                actions.append(.repeatSentence)
                actions.append(.readUntil(wordIndex: end, wpm: wpm))
            } else if roll < 0.5 {
                actions.append(.pause(seconds: rng.uniform(1.5...4)))
            }
            p += 1
        }
        return PerformancePlan(actions: actions)
    }
}
