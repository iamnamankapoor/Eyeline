import Foundation
import Testing
@testable import TrackingKit

/// The product's success criteria, measured on simulated deliveries of the fixture scripts.
/// Synthetic speech proves the engine meets the bar under the simulator's assumptions, not on real voices.
@Suite struct EvaluationTests {
    @Test func cleanReadStaysWithinOneLine() {
        let runs = Evaluation.results["clean read"]!.runs
        for run in runs {
            #expect(run.displayWithinLine >= 0.95, "display within one line \(run.displayWithinLine)")
            #expect(run.trackerWithinLine >= 0.95, "tracker within one line \(run.trackerWithinLine)")
        }
        #expect(Evaluation.results["clean read"]!.merged.falseJumps == 0)
    }

    @Test func recoversWithinTwoSecondsAfterATwentySecondAdLib() {
        let recoveries = Evaluation.results["ad-lib 20s"]!.merged.adLibRecovery
        #expect(recoveries.count == 30)
        #expect(Metrics.share(recoveries, within: 2) >= 0.9, "\(recoveries.sorted())")
    }

    @Test func recoversWithinThreeSecondsAfterSkippingAParagraph() {
        let recoveries = Evaluation.results["skip paragraph"]!.merged.skipRecovery
        #expect(recoveries.count == 30)
        #expect(Metrics.share(recoveries, within: 3) >= 0.9, "\(recoveries.sorted())")
    }

    @Test func followsARepeatedSentence() {
        let recoveries = Evaluation.results["repeat sentence"]!.merged.repeatRecovery
        #expect(recoveries.count == 30)
        #expect(Metrics.share(recoveries, within: 4) >= 0.9, "\(recoveries.sorted())")
    }

    @Test func falseJumpsStayBelowOnePerTenMinutes() {
        for name in ["mixed", "mixed chunked", "mixed slow recogniser"] {
            let metrics = Evaluation.results[name]!.merged
            #expect(metrics.speakingSeconds > 600, "\(name) needs enough speech to measure a rate")
            #expect(metrics.falseJumpsPer10Minutes < 1, "\(name): \(metrics.falseJumps) false jumps")
        }
    }

    /// Higher error rates are reported, not held to the clean-read bar. The floor only catches collapse.
    @Test func degradesGracefullyWithWordErrorRate() {
        for (name, floor) in [("mixed 15%", 0.85), ("mixed 20%", 0.8)] {
            let metrics = Evaluation.results[name]!.merged
            #expect(metrics.displayWithinLine >= floor, "\(name): \(metrics.displayWithinLine)")
            #expect(metrics.falseJumpsPer10Minutes < 2, "\(name): \(metrics.falseJumps) false jumps")
        }
    }

    @Test func printMetricsTable() {
        let rows = Evaluation.order.map { name -> [String] in
            let result = Evaluation.results[name]!
            return MetricsTable.row(name, wer: result.wer, result.merged)
        }
        func count(_ values: [Double], within limit: Double) -> String {
            "\(values.filter { $0 <= limit }.count)/\(values.count)"
        }
        let results = Evaluation.results
        let cleanWorst = results["clean read"]!.runs.map { min($0.displayWithinLine, $0.trackerWithinLine) }.min()!
        let targets = String(format: "Targets at 6%% WER: worst clean run in line %.1f%% (need 95%%); ", cleanWorst * 100)
            + "ad-lib recovered within 2 s \(count(results["ad-lib 20s"]!.merged.adLibRecovery, within: 2)) (need 9/10); "
            + "skip recovered within 3 s \(count(results["skip paragraph"]!.merged.skipRecovery, within: 3)) (need 9/10); "
            + String(format: "false jumps per 10 min in mixed runs %.2f (need < 1).", results["mixed"]!.merged.falseJumpsPer10Minutes)
        print("\nTrackingKit evaluation (synthetic speech; line = \(Int(Harness.lineTolerance)) words; recovery in seconds)\n"
              + MetricsTable.render(rows) + "\n" + targets + "\n")
    }
}

struct ScenarioResult: Sendable {
    let wer: Double
    let runs: [Metrics]

    var merged: Metrics {
        runs.reduce(into: Metrics()) { $0.merge($1) }
    }
}

enum Evaluation {
    typealias PlanBuilder = @Sendable (Fixture, inout SplitMix64) -> PerformancePlan

    static let order = [
        "clean read", "ad-lib 20s", "skip paragraph", "repeat sentence",
        "mixed", "mixed chunked", "mixed slow recogniser", "mixed 10%", "mixed 15%", "mixed 20%",
    ]

    /// Computed once and shared by every test, so the suite pays for each simulation once.
    static let results: [String: ScenarioResult] = {
        let clean = RecognizerModel.wer(0.06)
        var chunked = clean
        chunked.delivery = .chunked(0.2...0.5)
        var slow = clean
        slow.latencyMean = 0.8
        slow.latencyJitter = 0.25

        let scenarios: [(String, RecognizerModel, Int, PlanBuilder)] = [
            ("clean read", clean, 3, { f, r in Scenarios.cleanRead(f, &r) }),
            ("ad-lib 20s", clean, 10, { f, r in Scenarios.adLib(f, seconds: 20, &r) }),
            ("skip paragraph", clean, 10, { f, r in Scenarios.skipParagraph(f, &r) }),
            ("repeat sentence", clean, 10, { f, r in Scenarios.repeatSentence(f, &r) }),
            ("mixed", clean, 4, { f, r in Scenarios.mixed(f, &r) }),
            ("mixed chunked", chunked, 2, { f, r in Scenarios.mixed(f, &r) }),
            ("mixed slow recogniser", slow, 2, { f, r in Scenarios.mixed(f, &r) }),
            ("mixed 10%", .wer(0.10), 3, { f, r in Scenarios.mixed(f, &r) }),
            ("mixed 15%", .wer(0.15), 3, { f, r in Scenarios.mixed(f, &r) }),
            ("mixed 20%", .wer(0.20), 3, { f, r in Scenarios.mixed(f, &r) }),
        ]

        struct Job: Sendable {
            let scenario: Int
            let fixture: Int
            let seed: UInt64
        }
        var jobs: [Job] = []
        for (s, scenario) in scenarios.enumerated() {
            for f in Fixture.all.indices {
                for seed in 0..<scenario.2 {
                    jobs.append(Job(scenario: s, fixture: f, seed: UInt64(seed)))
                }
            }
        }

        let collector = Collector(count: jobs.count)
        DispatchQueue.concurrentPerform(iterations: jobs.count) { [jobs] index in
            let job = jobs[index]
            let (_, recognizer, _, buildPlan) = scenarios[job.scenario]
            let fixture = Fixture.all[job.fixture]
            var rng = SplitMix64(seed: 1_000_003 &* (job.seed + 1) &+ UInt64(job.fixture) &* 7_919 &+ UInt64(job.scenario))
            let plan = buildPlan(fixture, &rng)
            var simulator = SpeechSimulator(fixture: fixture, recognizer: recognizer, seed: rng.next())
            let trace = Harness.run(simulator.run(plan), script: fixture.script)
            collector.set(index, Metrics(trace))
        }

        let metrics = collector.values
        var results: [String: ScenarioResult] = [:]
        for (s, scenario) in scenarios.enumerated() {
            let runs = jobs.indices.filter { jobs[$0].scenario == s }.map { metrics[$0] }
            results[scenario.0] = ScenarioResult(wer: scenario.1.wordErrorRate, runs: runs)
        }
        return results
    }()
}

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [Metrics]

    init(count: Int) {
        slots = Array(repeating: Metrics(), count: count)
    }

    func set(_ index: Int, _ metrics: Metrics) {
        lock.withLock { slots[index] = metrics }
    }

    var values: [Metrics] {
        lock.withLock { slots }
    }
}
