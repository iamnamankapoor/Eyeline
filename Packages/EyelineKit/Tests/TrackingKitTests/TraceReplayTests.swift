import Foundation
import Testing
@testable import TrackingKit

/// Live sessions replayed through the tracker, call for call (see `TraceReplay`).
@Suite struct TraceReplayTests {
    static let dictation = TraceReplay.parse(DictationTrace.log)
    /// The word the tracker held on after the speaker re-read "the less anyone can tell you".
    static let held = 106

    @Test func sampleScriptHasTheAppsWordIndices() {
        #expect(SampleScript.words.count == 185)
        let logged = Self.dictation.compactMap(\.logged)
        #expect(logged.count == 142)
        for entry in logged {
            let next = SampleScript.words.dropFirst(entry.snapshot.position).prefix(3).map(\.text).joined(separator: " ")
            #expect(next == entry.next)
        }
    }

    @Test func followsTheLiveReadingToTheReread() {
        let frames = TraceReplay.run(Self.dictation, script: SampleScript.script).filter { $0.time <= 46.55 }
        #expect(frames.first { $0.time >= 41.45 }?.snapshot.position == Self.held)
        #expect(frames.allSatisfy { $0.snapshot.position <= Self.held && !($0.time > 1 && $0.snapshot.didJump) })
        #expect(frames.last?.snapshot.state == .tracking)
    }

    /// From 36.5 s to 44.7 s the voice gate reported silence while the speaker read words 87 to 106. Live, the
    /// display stopped at 88.6 and waited there for the commits.
    @Test func theDisplayCatchesUpWithCommitsMadeWhileTheGateReportsSilence() {
        let frames = TraceReplay.run(Self.dictation, script: SampleScript.script)
        let silentCommits = frames.filter { $0.event != nil && !$0.speaking && $0.time > 1 && $0.snapshot.position > Int($0.display) }
        #expect(silentCommits.count >= 10)
        for commit in silentCommits {
            let later = frames.first { $0.time >= commit.time + 0.5 }
            #expect(later.map { $0.display >= Double(commit.snapshot.position) - 0.05 } ?? false,
                    "commit \(commit.snapshot.position) at \(commit.time) s: display \(later?.display ?? -1) half a second later")
        }
    }

    /// T3. From 100.06 s the speaker talks off the script for the rest of the trace, and from 100.23 s the voice gate
    /// reports silence although the recogniser keeps delivering words. Live, the tracker stayed `.tracking` to the end.
    @Test func offScriptSpeechLeadsToWaitingEvenWhenTheVoiceGateMissesIt() {
        let offScript = 100.06
        let frames = TraceReplay.run(Self.dictation, script: SampleScript.script)
        let late = frames.filter { $0.time > offScript + 2 }
        #expect(late.count > 1_000)
        let tracking = late.first { $0.snapshot.state != .waiting }
        #expect(tracking == nil, "\(tracking.map { "\($0.snapshot.state) at \($0.time) s" } ?? "")")
        #expect(late.allSatisfy { $0.snapshot.position == Self.held })
    }

    /// T4. The speaker comes back to the held place and reads the next sentence, one word every 0.3 s, as more words
    /// of the hypothesis the recogniser has not finalised: after the re-read, after an off-script burst, after
    /// 50 unfinalised words, and after a final.
    @Test(arguments: [46.55, 102.29, 172.30, 193.17])
    func resumingAtTheHeldPlaceMovesOnWithinThreeSeconds(at branch: Double) throws {
        var events = Self.dictation.filter { $0.time <= branch }
        let base = try #require(events.lazy.compactMap { event -> [String]? in
            if case .transcript(let update) = event.input { update.volatile } else { nil }
        }.last)
        let next = SampleScript.words[Self.held...].filter(\.isSpoken).prefix(12).map(\.text)
        for n in 1...next.count {
            events.append(.init(time: branch + 0.3 * Double(n), input: .transcript(TranscriptUpdate(volatile: base + next.prefix(n)))))
        }
        let frames = TraceReplay.run(events, script: SampleScript.script)
        let resumed = branch + 0.3
        let moved = try #require(frames.first { $0.time >= resumed && $0.snapshot.position > 110 })
        #expect(moved.time - resumed <= 3)
        #expect(!frames.contains { $0.time >= resumed && $0.snapshot.didJump }, "resumed in place, not re-found")
        #expect(frames.last?.snapshot.state == .tracking)
        #expect(frames.last?.snapshot.position ?? 0 >= 119)
    }
}
