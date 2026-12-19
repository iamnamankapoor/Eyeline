import Foundation
import Testing
@testable import TrackingKit

/// Drives a tracker the way SpeechTranscriber delivers results: the volatile hypothesis grows a word per
/// update and is replaced by a final, after which it restarts empty.
private struct Speaker {
    var tracker: Tracker
    var time = 0.0
    var volatile: [String] = []
    var snapshots: [TrackerSnapshot] = []

    init(_ words: [ScriptWord]) {
        tracker = Tracker(script: PreparedScript(words: words))
        tracker.setSpeaking(true, at: 0)
    }

    init(script: PreparedScript) {
        tracker = Tracker(script: script)
        tracker.setSpeaking(true, at: 0)
    }

    mutating func say(_ text: String, every spacing: Double = 0.35) {
        for word in text.split(separator: " ") {
            time += spacing
            volatile.append(String(word))
            snapshots.append(tracker.ingest(TranscriptUpdate(volatile: volatile), at: time))
        }
    }

    mutating func finalize() {
        time += 0.2
        snapshots.append(tracker.ingest(TranscriptUpdate(finalized: volatile), at: time))
        volatile = []
    }

    mutating func say(sentence text: String) {
        say(text)
        finalize()
    }

    var position: Int { tracker.snapshot.position }
    var jumped: Bool { snapshots.contains { $0.didJump } }
}

private func words(_ text: String, section: Int = 0) -> [ScriptWord] {
    text.split(separator: " ").map { piece in
        let text = String(piece)
        let cue = text.hasPrefix("[") || text.hasPrefix("#")
        return ScriptWord(text: text, isSpoken: !cue, section: section)
    }
}

@Suite struct TrackerTests {
    @Test func followsReadingWordByWordAndEndsAtTheEnd() {
        let script = words("The quick brown fox jumps over the lazy dog before breakfast.")
        var speaker = Speaker(script)
        speaker.say("The quick brown fox jumps over the lazy dog before breakfast.")
        // The newest volatile word may still be partial, so the prompter may trail the speaker by a word.
        #expect(speaker.position >= script.count - 1)
        speaker.finalize()
        #expect(speaker.position == script.count)
        #expect(speaker.tracker.snapshot.state == .tracking)
        #expect(zip(speaker.snapshots, speaker.snapshots.dropFirst()).allSatisfy { $0.position <= $1.position })
        #expect(speaker.snapshots.allSatisfy { !$0.didJump && (0...1).contains($0.confidence) })
    }

    @Test func unspokenCuesAreSteppedOverWhenTheNextWordIsSpoken() {
        let script = words("Hello there [smile] and welcome")
        var speaker = Speaker(script)
        speaker.say(sentence: "Hello there")
        #expect(speaker.position == 2, "rests on the cue until the next spoken word")
        speaker.say(sentence: "and")
        #expect(speaker.position == 4)
        speaker.say(sentence: "welcome")
        #expect(speaker.position == 5)
    }

    @Test func numbersMatchWhicheverWayTheyAreWritten() {
        let script = words("It costs thirty-nine dollars a month and starts on the 3rd of March.")
        var speaker = Speaker(script)
        speaker.say(sentence: "It costs $39 a month and starts on the third of March.")
        #expect(speaker.position == script.count)
    }

    @Test func seekReanchorsAndIgnoresSpeechFromBeforeIt() {
        let fixture = Fixture.salesPitch
        var speaker = Speaker(script: fixture.script)
        speaker.say("Good afternoon, everyone, and thank you")
        let target = fixture.paragraphStarts[4]
        let seek = speaker.tracker.seek(to: target, at: speaker.time)
        #expect(seek.position == target)
        #expect(seek.didJump)
        // The words on screen at the seek become final afterwards; they must not move the prompter.
        speaker.finalize()
        #expect(speaker.position == target)
        let next = fixture.words[target..<(target + 6)].map(\.text).joined(separator: " ")
        speaker.say(sentence: next)
        #expect(speaker.position == target + 6)
        let jumpedAfterSeek = speaker.snapshots.dropFirst(5).contains { $0.didJump }
        #expect(!jumpedAfterSeek)
    }

    @Test func aPhraseTheScriptRepeatsDoesNotMoveThePrompter() {
        let script = words("Thank you so much for coming tonight. We have a lot to cover about the new library.", section: 0)
            + words("The library opens in March with twelve new reading rooms. Thank you so much for coming tonight, and enjoy the tour.", section: 1)
        var speaker = Speaker(script)
        speaker.tracker.seek(to: 17, at: 0)
        speaker.say(sentence: "The library opens in March")
        let held = speaker.position
        #expect(held == 22)
        // Off-script, long enough to be waiting, ending with the repeated phrase.
        speaker.say(sentence: "I really mean it, honestly, from all of us here")
        #expect(speaker.tracker.snapshot.state == .waiting)
        speaker.say(sentence: "thank you so much for coming tonight")
        #expect(speaker.position == held)
        #expect(!speaker.jumped)
    }

    @Test func adLibHoldsThenWaitsThenResumesWithoutAJump() {
        let fixture = Fixture.courseLesson
        let start = fixture.paragraphStarts[1]
        var speaker = Speaker(script: fixture.script)
        speaker.tracker.seek(to: start, at: 0)
        speaker.say(sentence: fixture.words[start..<(start + 12)].map(\.text).joined(separator: " "))
        let held = speaker.position
        #expect(held == start + 12)
        speaker.say(sentence: "sorry I lost my train of thought there let me get some water")
        #expect(speaker.tracker.snapshot.state == .waiting)
        #expect(speaker.position == held)
        speaker.say(fixture.words[held..<(held + 4)].map(\.text).joined(separator: " "))
        #expect(speaker.tracker.snapshot.state == .tracking)
        #expect(speaker.position > held)
        #expect(!speaker.jumped)
    }

    @Test func aSkippedParagraphIsReacquiredWithAJump() {
        let fixture = Fixture.founderUpdate
        let start = fixture.paragraphStarts[2]
        var speaker = Speaker(script: fixture.script)
        speaker.tracker.seek(to: start, at: 0)
        speaker.say(sentence: fixture.words[start..<(start + 10)].map(\.text).joined(separator: " "))
        let landing = fixture.paragraphStarts[4]
        speaker.say(sentence: fixture.words[landing..<(landing + 8)].map(\.text).joined(separator: " "))
        #expect(speaker.jumped)
        #expect(speaker.position == landing + 8)
    }

    @Test func revisedVolatileWordsNeverPullThePositionBack() {
        let script = words("we grew revenue by forty percent in the third quarter of the year")
        var tracker = Tracker(script: PreparedScript(words: script))
        tracker.setSpeaking(true, at: 0)
        let hypotheses: [[String]] = [
            ["we"], ["we", "grew"], ["we", "grew", "revenue"], ["we", "grew", "revenues"], ["we", "group"],
            ["we", "grew", "revenue", "by"], ["we", "grew", "revenue", "by", "40"], ["we", "grew", "revenue", "by", "4"],
            ["we", "grew", "revenue", "by", "40%", "in"], ["we", "grew", "revenue", "by", "40%", "in", "the", "3rd"],
            ["we", "grew", "revenue", "buy", "40%", "in", "the", "third", "quarter"],
        ]
        let spoken = [1, 2, 3, 3, 3, 4, 5, 5, 7, 9, 10]
        var previous = 0
        for (n, hypothesis) in hypotheses.enumerated() {
            let snapshot = tracker.ingest(TranscriptUpdate(volatile: hypothesis), at: Double(n) * 0.3 + 0.3)
            #expect(snapshot.position >= previous, "update \(n) moved back")
            #expect(snapshot.position <= spoken[n], "update \(n) ran ahead of the speaker")
            previous = snapshot.position
        }
        #expect(previous >= 9)
    }

    /// Apple SpeechTranscriber (volatile + fast results, en_US, macOS 27) on synthesized audio of this script,
    /// as recorded by the lead. The first sentence and a half were never transcribed; finals are per sentence;
    /// the newest volatile word is often partial ("$3", "3r", "Pat"); the final says "launch" for "launched".
    @Test func replaysARealSpeechTranscriberStream() {
        let text = "This is Offbook. Your words sit right under the camera, so when you read them you are looking at the people you are talking to. It costs thirty nine dollars, and we launched on March third with Dr. Patel."
        let script = words(text)
        let index = { (word: String) in script.firstIndex { $0.text == word }! }
        var tracker = Tracker(script: PreparedScript(words: script))
        tracker.setSpeaking(true, at: 0)
        var time = 0.0
        var snapshots: [TrackerSnapshot] = []
        func volatile(_ line: String) {
            time += 0.3
            snapshots.append(tracker.ingest(TranscriptUpdate(volatile: line.split(separator: " ").map(String.init)), at: time))
        }
        func final(_ line: String) {
            time += 0.3
            snapshots.append(tracker.ingest(TranscriptUpdate(finalized: line.split(separator: " ").map(String.init)), at: time))
        }

        let first = "So when you read them, you are looking at the people you are talking to.".split(separator: " ")
        for n in 1...first.count { volatile(first.prefix(n).joined(separator: " ")) }
        final("So when you read them, you are looking at the people you are talking to.")
        #expect(tracker.snapshot.position == index("It"))

        for line in ["It", "It cost", "It costs", "It costs $", "It costs $3"] { volatile(line) }
        #expect(tracker.snapshot.position <= index("thirty"), "a partial number must not count as the number")
        for line in [
            "It costs $39.", "It costs $39. and", "It costs $39. and we", "It costs $39. and we launch",
            "It costs $39. and we launch on", "It costs $39. and we launch on March", "It costs $39. and we launch on March 3",
            "It costs $39. and we launch on March 3r", "It costs $39. and we launch on March 3rd",
            "It costs $39. and we launch on March 3rd with", "It costs $39. and we launch on March 3rd with Dr",
            "It costs $39. and we launch on March 3rd with Dr.", "It costs $39. and we launch on March 3rd with Dr. Pat",
            "It costs $39. and we launch on March 3rd with Dr. Patel",
        ] { volatile(line) }
        final("It costs $39 and we launch on March 3rd with Dr. Patel.")

        #expect(tracker.snapshot.position == script.count)
        #expect(tracker.snapshot.state == .tracking)
        #expect(snapshots.filter(\.didJump).count == 1, "one jump: finding the speaker after the untranscribed opening")
        let positions = snapshots.map(\.position)
        #expect(zip(positions, positions.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(snapshots.allSatisfy { (0...1).contains($0.confidence) })
    }

    @Test func hintsPreferNamesAndJargonOverEverydayWords() {
        let script = Fixture.salesPitch.script
        let hints = script.hints(from: 0, span: 160, limit: 10)
        #expect(hints.count == 10)
        #expect(Set(hints).count == hints.count)
        #expect(Array(hints.prefix(6)).sorted() == ["CFO", "Dana", "Ledgerly", "Northwind", "Raman", "Whitfield"])
        for everyday in ["the", "and", "Good", "making", "name", "team", "smile", "[smile]"] {
            #expect(!hints.contains(everyday))
        }
        #expect(script.hints(from: 0, span: 160, limit: 3) == Array(hints.prefix(3)))
        #expect(script.hints(from: script.words.count, span: 10, limit: 5).isEmpty)
    }

    @Test func degenerateScriptsAndStreamsKeepTheSnapshotValid() {
        let scripts: [[ScriptWord]] = [
            [],
            words("[pause] [smile] # Heading"),
            Fixture.founderUpdate.words,
        ]
        let vocabulary = Fixture.founderUpdate.words.map(\.text) + ["", "um", "$", "3r", "...", "Größe", "🙂", "1,2,3", "don't"]
        for script in scripts {
            var tracker = Tracker(script: PreparedScript(words: script))
            var rng = SplitMix64(seed: UInt64(script.count))
            var time = 0.0
            for step in 0..<3_000 {
                // Time mostly moves forward, sometimes stalls or runs backwards.
                time += rng.uniform(-0.05...0.4)
                let snapshot: TrackerSnapshot
                switch rng.int(0..<10) {
                case 0: snapshot = tracker.setSpeaking(rng.chance(0.7), at: time)
                case 1: snapshot = tracker.tick(at: time)
                case 2: snapshot = tracker.seek(to: rng.int(-5..<(script.count + 5)), at: time)
                default:
                    let finalized = (0..<rng.int(0..<4)).map { _ in rng.pick(vocabulary) }
                    let volatile = (0..<rng.int(0..<12)).map { _ in rng.pick(vocabulary) }
                    snapshot = tracker.ingest(TranscriptUpdate(finalized: finalized, volatile: volatile), at: time)
                }
                #expect((0...script.count).contains(snapshot.position), "step \(step)")
                #expect((0...1).contains(snapshot.confidence), "step \(step)")
            }
        }
    }
}
