import Foundation
import Testing
@testable import TrackingKit

private func tracking(_ position: Int, didJump: Bool = false) -> TrackerSnapshot {
    TrackerSnapshot(position: position, state: .tracking, confidence: 1, didJump: didJump)
}

/// Commits one word every `1 / rate` seconds while speaking, from `start` for `seconds`.
private func read(_ pace: inout PaceController, from start: Int, rate: Double, seconds: Double, at time: Double) -> (position: Int, time: Double) {
    var position = start
    var t = time
    while t < time + seconds {
        t += 1 / rate
        position += 1
        pace.observe(tracking(position), speaking: true, at: t)
    }
    return (position, t)
}

@Suite struct PaceControllerTests {
    @Test func scrollsContinuouslyAndNeverBackwardsThroughARealisticRead() {
        let fixture = Fixture.courseLesson
        var rng = SplitMix64(seed: 7)
        var simulator = SpeechSimulator(fixture: fixture, recognizer: .wer(0.06), seed: rng.next())
        let simulation = simulator.run(Scenarios.cleanRead(fixture, &rng))
        var tracker = Tracker(script: fixture.script)
        let config = PaceConfig.default
        var pace = PaceController(config: config)
        var speaking = false
        var next = 0
        var previous = pace.position(at: 0)
        var jumpedThisFrame = false
        let frame = 1.0 / 120
        var largestStep = 0.0
        var time = 0.0
        while time < simulation.endTime {
            time += frame
            while next < simulation.events.count, simulation.events[next].time <= time {
                let (eventTime, event) = simulation.events[next]
                let snapshot: TrackerSnapshot
                switch event {
                case .transcript(let update): snapshot = tracker.ingest(update, at: eventTime)
                case .speaking(let value):
                    speaking = value
                    snapshot = tracker.setSpeaking(value, at: eventTime)
                }
                jumpedThisFrame = jumpedThisFrame || snapshot.didJump
                pace.observe(snapshot, speaking: speaking, at: eventTime)
                next += 1
            }
            let position = pace.position(at: time)
            if !jumpedThisFrame {
                #expect(position >= previous, "moved backwards at \(time)")
                largestStep = max(largestStep, position - previous)
            }
            jumpedThisFrame = false
            previous = position
        }
        #expect(largestStep <= config.maxCatchUpWordsPerSecond * frame + 1e-9)
        #expect(previous > Double(fixture.words.count) - 3)
    }

    @Test func stopsWithin200MillisecondsOfSilence() {
        var pace = PaceController()
        let (position, end) = read(&pace, from: 0, rate: 2.5, seconds: 5, at: 0)
        pace.observe(tracking(position), speaking: false, at: end)
        let atStop = pace.position(at: end + 0.2)
        #expect(pace.position(at: end + 3) == atStop)
    }

    @Test func stopsWhenTrackingStartsWaiting() {
        var pace = PaceController()
        let (position, end) = read(&pace, from: 0, rate: 2.5, seconds: 5, at: 0)
        pace.observe(TrackerSnapshot(position: position, state: .waiting, confidence: 0.2, didJump: false), speaking: true, at: end)
        let atStop = pace.position(at: end + 0.2)
        #expect(pace.position(at: end + 3) == atStop)
    }

    /// The recogniser shows a word about a second after it is spoken, in bursts, so the last words of a phrase
    /// are committed after the voice gate has reported silence (a live trace: 98 -> 106 committed in silence
    /// while the display stood at 97.5).
    @Test func catchesUpToCommitsThatArriveAfterSilence() {
        var pace = PaceController()
        var (position, end) = read(&pace, from: 0, rate: 2.5, seconds: 5, at: 0)
        pace.observe(tracking(position), speaking: false, at: end)
        for (delay, words) in [(0.2, 2), (0.6, 1), (1.2, 3)] {
            position += words
            pace.observe(tracking(position), speaking: false, at: end + delay)
            let reached = pace.position(at: end + delay + 0.5)
            #expect(reached >= Double(position) - 0.05, "commit \(position) at +\(delay) s: display \(reached) half a second later")
        }
        let settled = pace.position(at: end + 5)
        #expect(settled <= Double(position) + 0.5)
        #expect(pace.position(at: end + 8) == settled)
    }

    /// The lead over the last commit predicts words being spoken. Once speech stops nothing more is being
    /// spoken: the display stops where it is and waits for the commits to pass it.
    @Test func holdsAheadOfTheLastCommitOnceSpeechStops() {
        var pace = PaceController()
        let (position, end) = read(&pace, from: 0, rate: 2.5, seconds: 5, at: 0)
        pace.observe(tracking(position), speaking: false, at: end)
        let atSilence = pace.position(at: end)
        #expect(atSilence > Double(position) + 0.5, "the display leads the commits while the speaker talks")
        #expect(pace.position(at: end + 0.5) == atSilence, "no further advance after silence")
        pace.observe(tracking(position + 1), speaking: false, at: end + 0.5)
        #expect(pace.position(at: end + 1) == atSilence, "a commit behind the display neither moves it nor pulls it back")
        pace.observe(tracking(position + 4), speaking: false, at: end + 1)
        let settled = pace.position(at: end + 4)
        #expect(abs(settled - Double(position + 4)) <= 0.05, "settles on the commit that passed it: \(settled)")
    }

    @Test func neverRunsFarAheadOfTheLastCommit() {
        let config = PaceConfig.default
        var pace = PaceController(config: config)
        let (position, end) = read(&pace, from: 0, rate: 2.5, seconds: 4, at: 0)
        let ceiling = Double(position) + pace.wordsPerSecond * config.recognizerDelay + config.maxLeadBeyondCommit
        // Still speaking, but nothing more matches (an ad-lib not yet declared).
        for step in 1...50 {
            pace.observe(tracking(position), speaking: true, at: end + Double(step) * 0.2)
        }
        let after = pace.position(at: end + 10)
        #expect(after <= ceiling + 1e-9)
        #expect(after > Double(position))
    }

    @Test func aJumpMovesTheDisplayAtOnceInEitherDirection() {
        var pace = PaceController()
        let (_, end) = read(&pace, from: 0, rate: 2.5, seconds: 3, at: 0)
        pace.observe(tracking(120, didJump: true), speaking: true, at: end)
        #expect(pace.position(at: end) == 120)
        pace.observe(tracking(40, didJump: true), speaking: true, at: end + 1)
        #expect(pace.position(at: end + 1) == 40)
    }

    @Test func absorbsACorrectionSmoothlyWithinAboutHalfASecond() {
        var pace = PaceController()
        let (position, end) = read(&pace, from: 0, rate: 2.5, seconds: 6, at: 0)
        let before = pace.position(at: end)
        // A burst: the recogniser delivers three words at once.
        pace.observe(tracking(position + 3), speaking: true, at: end)
        #expect(pace.position(at: end + 0.01) < before + 0.3, "corrections are scrolled, not jumped")
        let settled = pace.position(at: end + 0.6)
        let target = Double(position + 3) + pace.wordsPerSecond * (PaceConfig.default.recognizerDelay + 0.6)
        #expect(abs(settled - target) < 0.5)
    }

    @Test func measuresTheSpeakersPace() {
        var pace = PaceController()
        _ = read(&pace, from: 0, rate: 3.2, seconds: 12, at: 0)
        #expect(abs(pace.wordsPerSecond - 3.2) < 0.25)
    }

    @Test func pacedModeAdvancesOnlyWhileSpeaking() {
        var pace = PaceController()
        pace.advanceWithoutTracking(speaking: true, at: 0)
        pace.advanceWithoutTracking(speaking: true, at: 4)
        let spoken = pace.position(at: 4)
        #expect(abs(spoken - 10) < 0.1)
        pace.advanceWithoutTracking(speaking: false, at: 4)
        let stopped = pace.position(at: 4.2)
        #expect(pace.position(at: 8) == stopped)
        #expect(stopped - spoken < 0.5)
    }
}
