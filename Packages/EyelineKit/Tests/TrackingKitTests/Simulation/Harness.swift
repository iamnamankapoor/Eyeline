import Foundation
@testable import TrackingKit

/// Plays a simulation through a Tracker and a PaceController the way the app would, sampling both at 20 Hz.
enum Harness {
    /// One prompter line is about eight words: the tolerance in every "within one line" measure.
    static let lineTolerance = 8.0
    static let sampleInterval = 0.05

    struct Sample {
        let time: Double
        let truth: Int
        let activity: Activity
        let trackerPosition: Int
        let state: TrackingState
        let display: Double
    }

    struct Move {
        let time: Double
        let from: Int
        let to: Int
        let didJump: Bool
    }

    struct Trace {
        let simulation: Simulation
        var samples: [Sample] = []
        var moves: [Move] = []
        var ingestNanoseconds: [UInt64] = []
    }

    static func run(
        _ simulation: Simulation,
        script: PreparedScript,
        tracker trackerConfig: TrackerConfig = .default,
        pace paceConfig: PaceConfig = .default
    ) -> Trace {
        var trace = Trace(simulation: simulation)
        var tracker = Tracker(script: script, config: trackerConfig)
        var pace = PaceController(config: paceConfig, startPosition: Double(simulation.startWord))
        if simulation.startWord > 0 {
            tracker.seek(to: simulation.startWord, at: 0)
        }
        var speaking = false
        var next = 0
        var time = 0.0

        func record(_ before: Int, _ snapshot: TrackerSnapshot, at time: Double) {
            if snapshot.position != before {
                trace.moves.append(Move(time: time, from: before, to: snapshot.position, didJump: snapshot.didJump))
            }
            pace.observe(snapshot, speaking: speaking, at: time)
        }

        while time <= simulation.endTime {
            while next < simulation.events.count, simulation.events[next].time <= time {
                let (eventTime, event) = simulation.events[next]
                let before = tracker.snapshot.position
                switch event {
                case .transcript(let update):
                    let start = DispatchTime.now().uptimeNanoseconds
                    let snapshot = tracker.ingest(update, at: eventTime)
                    trace.ingestNanoseconds.append(DispatchTime.now().uptimeNanoseconds - start)
                    record(before, snapshot, at: eventTime)
                case .speaking(let isSpeaking):
                    speaking = isSpeaking
                    record(before, tracker.setSpeaking(isSpeaking, at: eventTime), at: eventTime)
                }
                next += 1
            }
            let before = tracker.snapshot.position
            record(before, tracker.tick(at: time), at: time)
            trace.samples.append(Sample(
                time: time,
                truth: simulation.truth(at: time),
                activity: simulation.activity(at: time),
                trackerPosition: tracker.snapshot.position,
                state: tracker.snapshot.state,
                display: pace.position(at: time)
            ))
            time += sampleInterval
        }
        return trace
    }
}

/// The product metrics, measured on one or more traces.
struct Metrics {
    var runs = 0
    var speakingSeconds = 0.0
    var readingSeconds = 0.0
    var displayWithinLineSeconds = 0.0
    var trackerWithinLineSeconds = 0.0
    var trackerLag: [Double] = []
    var displayLag: [Double] = []
    var adLibRecovery: [Double] = []
    var skipRecovery: [Double] = []
    var crossSectionSkipRecovery: [Double] = []
    var repeatRecovery: [Double] = []
    var jumps = 0
    var falseJumps = 0
    var wrongWaitingSeconds = 0.0

    init() {}

    init(_ trace: Harness.Trace) {
        let tolerance = Harness.lineTolerance
        let dt = Harness.sampleInterval
        let samples = trace.samples
        runs = 1

        var excluded = Array(repeating: false, count: samples.count)
        let disruptions = trace.simulation.disruptions
        for (n, disruption) in disruptions.enumerated() where disruption.resumeTime.isFinite {
            let windowEnd = n + 1 < disruptions.count ? disruptions[n + 1].start : trace.simulation.endTime
            let recovery = Self.recovery(after: disruption, until: windowEnd, samples: samples)
            switch disruption.kind {
            case .adLib: adLibRecovery.append(recovery)
            case .skip:
                skipRecovery.append(recovery)
                if disruption.crossesSection { crossSectionSkipRecovery.append(recovery) }
            case .repeatSentence: repeatRecovery.append(recovery)
            }
            let end = disruption.resumeTime + (recovery.isFinite ? recovery : windowEnd - disruption.resumeTime)
            for (i, sample) in samples.enumerated() where sample.time >= disruption.resumeTime && sample.time < end {
                excluded[i] = true
            }
        }

        for (i, sample) in samples.enumerated() where sample.activity != .silent {
            speakingSeconds += dt
            let trackerError = abs(Double(sample.trackerPosition - sample.truth))
            if abs(sample.display - Double(sample.truth)) <= tolerance { displayWithinLineSeconds += dt }
            if trackerError <= tolerance { trackerWithinLineSeconds += dt }
            guard sample.activity == .reading else { continue }
            readingSeconds += dt
            trackerLag.append(Double(sample.truth - sample.trackerPosition))
            displayLag.append(Double(sample.truth) - sample.display)
            if sample.state == .waiting, trackerError <= tolerance, !excluded[i] { wrongWaitingSeconds += dt }
        }

        // A false jump: a re-acquisition that lands more than a line from the speaker, or any other move of
        // two or more words that takes an in-line prompter out of line. One-word steps across the arbitrary
        // line boundary are not jumps.
        for move in trace.moves where move.time > 0 {
            if move.didJump { jumps += 1 }
            let truth = trace.simulation.truth(at: move.time)
            let errorAfter = abs(Double(move.to - truth))
            let errorBefore = abs(Double(move.from - truth))
            let leftTheLine = errorBefore <= tolerance && abs(move.to - move.from) >= 2
            if errorAfter > tolerance, move.didJump || leftTheLine { falseJumps += 1 }
        }
    }

    /// Seconds from the speaker resuming the script until the tracker is tracking, within one line,
    /// has accepted at least one resumed word, and stays within one line for the next second.
    static func recovery(after disruption: Disruption, until windowEnd: Double, samples: [Harness.Sample]) -> Double {
        let tolerance = Harness.lineTolerance
        for (i, sample) in samples.enumerated() where sample.time >= disruption.resumeTime && sample.time < windowEnd {
            guard sample.state == .tracking,
                  abs(Double(sample.trackerPosition - sample.truth)) <= tolerance,
                  sample.trackerPosition > disruption.resumeWord else { continue }
            let holdEnd = min(sample.time + 1, windowEnd)
            let holds = samples[i...].prefix { $0.time <= holdEnd }.allSatisfy {
                abs(Double($0.trackerPosition - $0.truth)) <= tolerance
            }
            if holds { return sample.time - disruption.resumeTime }
        }
        return .infinity
    }

    mutating func merge(_ other: Metrics) {
        runs += other.runs
        speakingSeconds += other.speakingSeconds
        readingSeconds += other.readingSeconds
        displayWithinLineSeconds += other.displayWithinLineSeconds
        trackerWithinLineSeconds += other.trackerWithinLineSeconds
        trackerLag += other.trackerLag
        displayLag += other.displayLag
        adLibRecovery += other.adLibRecovery
        skipRecovery += other.skipRecovery
        crossSectionSkipRecovery += other.crossSectionSkipRecovery
        repeatRecovery += other.repeatRecovery
        jumps += other.jumps
        falseJumps += other.falseJumps
        wrongWaitingSeconds += other.wrongWaitingSeconds
    }

    var displayWithinLine: Double { displayWithinLineSeconds / max(speakingSeconds, 1e-9) }
    var trackerWithinLine: Double { trackerWithinLineSeconds / max(speakingSeconds, 1e-9) }
    var falseJumpsPer10Minutes: Double { Double(falseJumps) / max(speakingSeconds / 600, 1e-9) }
    var wrongWaitingShare: Double { wrongWaitingSeconds / max(readingSeconds, 1e-9) }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        let rank = min(sorted.count - 1, max(0, Int((p * Double(sorted.count - 1)).rounded())))
        return sorted[rank]
    }

    static func share(_ values: [Double], within limit: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        return Double(values.filter { $0 <= limit }.count) / Double(values.count)
    }
}

/// Fixed-width rows for the metrics table printed in `swift test` output.
enum MetricsTable {
    static let header = [
        "scenario", "runs", "WER", "min", "line(disp)", "line(trk)", "lag trk p50/p95", "lag disp p50/p95",
        "adlib rec p50/p90/max", "skip rec p50/p90/max", "x-section skips n:p50/p90", "repeat rec p50/p90", "jumps", "false/10m", "wrong wait",
    ]

    static func row(_ scenario: String, wer: Double, _ m: Metrics) -> [String] {
        func seconds(_ values: [Double], _ ps: [Double]) -> String {
            guard !values.isEmpty else { return "-" }
            return ps.map { p in
                let value = Metrics.percentile(values, p)
                return value.isFinite ? String(format: "%.1f", value) : "inf"
            }.joined(separator: "/")
        }
        return [
            scenario,
            "\(m.runs)",
            String(format: "%.0f%%", wer * 100),
            String(format: "%.0f", m.speakingSeconds / 60),
            String(format: "%.1f%%", m.displayWithinLine * 100),
            String(format: "%.1f%%", m.trackerWithinLine * 100),
            String(format: "%.1f/%.1f", Metrics.percentile(m.trackerLag, 0.5), Metrics.percentile(m.trackerLag, 0.95)),
            String(format: "%.1f/%.1f", Metrics.percentile(m.displayLag, 0.5), Metrics.percentile(m.displayLag, 0.95)),
            seconds(m.adLibRecovery, [0.5, 0.9, 1]),
            seconds(m.skipRecovery, [0.5, 0.9, 1]),
            m.crossSectionSkipRecovery.isEmpty ? "-" : "\(m.crossSectionSkipRecovery.count):" + seconds(m.crossSectionSkipRecovery, [0.5, 0.9]),
            seconds(m.repeatRecovery, [0.5, 0.9]),
            "\(m.jumps)",
            String(format: "%.2f", m.falseJumpsPer10Minutes),
            String(format: "%.1f%%", m.wrongWaitingShare * 100),
        ]
    }

    static func render(_ rows: [[String]]) -> String {
        let all = [header] + rows
        let widths = header.indices.map { column in all.map { $0[column].count }.max() ?? 0 }
        return all.map { row in
            row.enumerated().map { column, cell in
                cell.padding(toLength: widths[column], withPad: " ", startingAt: 0)
            }.joined(separator: " | ")
        }.joined(separator: "\n")
    }
}
