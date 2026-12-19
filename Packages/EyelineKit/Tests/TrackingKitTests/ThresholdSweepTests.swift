import Foundation
import Testing
@testable import TrackingKit

/// Compares tracker configurations on identical simulated runs, for tuning thresholds.
/// Opt-in because it is slow: `TRACKING_SWEEP=1 swift test --filter ThresholdSweepTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TRACKING_SWEEP"] != nil))
struct ThresholdSweepTests {
    @Test func compareConfigurations() {
        var strict = TrackerConfig()
        strict.nearAheadTokens = 0
        var heavier = TrackerConfig()
        heavier.sameSectionWeight = 3.5
        let variants: [(String, TrackerConfig)] = [("default", .default), ("strict T7", strict), ("weight 3.5", heavier)]

        let scenarios: [(String, RecognizerModel, Int, Evaluation.PlanBuilder)] = [
            ("skip", .wer(0.06), 10, { f, r in Scenarios.skipParagraph(f, &r) }),
            ("adlib", .wer(0.06), 10, { f, r in Scenarios.adLib(f, seconds: 20, &r) }),
            ("mixed", .wer(0.06), 8, { f, r in Scenarios.mixed(f, &r) }),
            ("mixed15", .wer(0.15), 6, { f, r in Scenarios.mixed(f, &r) }),
        ]
        var rows: [[String]] = []
        for (name, config) in variants {
            for (s, scenario) in scenarios.enumerated() {
                var merged = Metrics()
                for (f, fixture) in Fixture.all.enumerated() {
                    for seed in 0..<scenario.2 {
                        // Seeds disjoint from the evaluation suite's, so tuning here is checked there.
                        var rng = SplitMix64(seed: 1_000_003 &* UInt64(seed + 1) &+ UInt64(f) &* 7_919 &+ UInt64(s + 50))
                        let plan = scenario.3(fixture, &rng)
                        var simulator = SpeechSimulator(fixture: fixture, recognizer: scenario.1, seed: rng.next())
                        merged.merge(Metrics(Harness.run(simulator.run(plan), script: fixture.script, tracker: config)))
                    }
                }
                rows.append(MetricsTable.row("\(name) \(scenario.0)", wer: scenario.1.wordErrorRate, merged))
            }
        }
        print(MetricsTable.render(rows))
    }
}
