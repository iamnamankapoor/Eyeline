import Foundation
import Testing
@testable import TrackingKit

@Suite struct PerformanceTests {
    /// Requirement: `ingest` well under 1 ms typical on a 5,000-word script. This test runs in whatever
    /// configuration `swift test` builds (debug by default, which is several times slower than release), so
    /// its bound is a generous 5 ms average; the printed numbers are the ones to read.
    @Test func ingestStaysFastOnAFiveThousandWordScript() {
        // Every fixture three times: over 5,000 words in which every phrase occurs at least three times, the
        // worst case for re-acquisition because no run is unique until it is long.
        let big = Fixture(name: "long", markdown: Array(repeating: Fixture.all, count: 3).joined().map(\.markdown).joined(separator: "\n\n"))
        #expect(big.spokenWordCount >= 5_000)

        var rng = SplitMix64(seed: 11)
        let plan = Scenarios.mixed(big, &rng)
        var simulator = SpeechSimulator(fixture: big, recognizer: .wer(0.10), seed: rng.next())
        let simulation = simulator.run(plan)
        let trace = Harness.run(simulation, script: big.script)

        let micros = trace.ingestNanoseconds.map { Double($0) / 1_000 }
        let average = micros.reduce(0, +) / Double(micros.count)
        let p50 = Metrics.percentile(micros, 0.5), p99 = Metrics.percentile(micros, 0.99)
        print(String(format: "ingest on %d-word script: %d updates, mean %.0f µs, p50 %.0f µs, p99 %.0f µs, max %.0f µs",
                     big.spokenWordCount, micros.count, average, p50, p99, micros.max() ?? 0))
        #expect(micros.count > 1_000)
        #expect(average < 5_000)
    }

    /// A recogniser that never finalises (DictationTranscriber) sends its whole hypothesis on every update, so
    /// `ingest` must not cost more as the hypothesis grows. Reads the script and then talks off it, one word per
    /// update and without a final, to 3,000 words (20 minutes of speech).
    @Test func ingestStaysFlatAsAnUnfinalisedHypothesisGrows() {
        let script = SampleScript.words.filter(\.isSpoken).map(\.text)
        let offScript = "so anyway the kettle was still on the stove when we got back from the harbour".split(separator: " ").map(String.init)
        let hypothesis = script + (0..<3_000).map { offScript[$0 % offScript.count] }
        var tracker = Tracker(script: SampleScript.script)
        tracker.seek(to: 1, at: 0)
        tracker.setSpeaking(true, at: 0)
        var micros: [Double] = []
        var readThrough = 0
        for count in 1...3_000 {
            let update = TranscriptUpdate(volatile: Array(hypothesis.prefix(count)))
            let start = DispatchTime.now().uptimeNanoseconds
            tracker.ingest(update, at: Double(count) * 0.3)
            micros.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000)
            if count == script.count { readThrough = tracker.snapshot.position }
        }
        func mean(_ words: ClosedRange<Int>) -> Double {
            micros[(words.lowerBound - 1)..<words.upperBound].reduce(0, +) / Double(words.count)
        }
        let at300 = mean(251...300), at3000 = mean(2_951...3_000)
        print(String(format: "ingest with an unfinalised hypothesis: mean %.0f µs at 251-300 words, %.0f µs at 2,951-3,000 words", at300, at3000))
        #expect(readThrough >= SampleScript.words.count - 2, "followed the reading inside one long hypothesis")
        #expect(at300 < 1_000)
        #expect(at3000 < 1_000)
    }
}
