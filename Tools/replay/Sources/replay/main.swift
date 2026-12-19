import AVFoundation
import CoreMedia
import ScriptKit
import Speech
import TrackingKit

// Script on screen vs. what is actually said (with an ad-lib, then a skipped paragraph).
let scriptText = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let parsed = ScriptParser.parse(scriptText)
let words = parsed.tokens.map { ScriptWord(text: $0.text, isSpoken: $0.kind == .spoken, section: $0.section) }
var tracker = Tracker(script: PreparedScript(words: words))

let transcriber = SpeechTranscriber(locale: Locale(identifier: "en_US"), transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[2]))
let analyzer = try await SpeechAnalyzer(inputAudioFile: file, modules: [transcriber], finishAfterFile: true)
_ = tracker.setSpeaking(true, at: 0)
var last = -1
var lastState = TrackingState.idle
for try await result in transcriber.results {
    let heard = String(result.text.characters).split(whereSeparator: \.isWhitespace).map(String.init)
    let time = result.range.end.seconds
    let snap = tracker.ingest(result.isFinal ? TranscriptUpdate(finalized: heard, volatile: []) : TranscriptUpdate(finalized: [], volatile: heard), at: time)
    let tick = tracker.tick(at: time)
    if tick.position != last || tick.state != lastState {
        let around = words[max(tick.position - 3, 0)..<min(tick.position, words.count)].map(\.text).joined(separator: " ")
        print(String(format: "%6.1fs", time), "pos \(tick.position)/\(words.count)", tick.state, snap.didJump ? "JUMP" : "    ", "| …\(around) ▌ heard: …\(heard.suffix(4).joined(separator: " "))")
        last = tick.position
        lastState = tick.state
    }
}
_ = analyzer
print("final position \(tracker.snapshot.position) of \(words.count)")
