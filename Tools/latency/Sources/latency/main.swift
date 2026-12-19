import AVFoundation
import CoreMedia
import Speech

// Feeds an audio file to the recogniser at real-time pace, the way a microphone would,
// and reports how long after each word is spoken it first shows up in a live result.
//
// usage: latency <audio file> [chunk milliseconds] [fast|nofast|dictation|dictation-frequent]

let arguments = CommandLine.arguments
let url = URL(fileURLWithPath: arguments[1])
let chunkMilliseconds = arguments.count > 2 ? Double(arguments[2])! : 100
let variant = arguments.count > 3 ? arguments[3] : "fast"
let fast = variant

struct Heard: Sendable { var text: AttributedString; var isFinal: Bool }
let locale = Locale(identifier: "en_US")
let transcriber: any SpeechModule
let heardStream: AsyncThrowingStream<Heard, Error>
if variant.hasPrefix("dictation") {
    var reporting: Set<DictationTranscriber.ReportingOption> = [.volatileResults]
    if variant == "dictation-frequent" { reporting.insert(.frequentFinalization) }
    let module = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [], reportingOptions: reporting, attributeOptions: [.audioTimeRange])
    transcriber = module
    heardStream = AsyncThrowingStream { c in Task { do { for try await r in module.results { c.yield(Heard(text: r.text, isFinal: r.isFinal)) }; c.finish() } catch { c.finish(throwing: error) } } }
} else {
    var reporting: Set<SpeechTranscriber.ReportingOption> = [.volatileResults]
    if variant == "fast" { reporting.insert(.fastResults) }
    let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: reporting, attributeOptions: [.audioTimeRange])
    transcriber = module
    heardStream = AsyncThrowingStream { c in Task { do { for try await r in module.results { c.yield(Heard(text: r.text, isFinal: r.isFinal)) }; c.finish() } catch { c.finish(throwing: error) } } }
}
if await AssetInventory.status(forModules: [transcriber]) != .installed, let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
    print("installing speech assets…")
    try await request.downloadAndInstall()
}

let file = try AVAudioFile(forReading: url)
guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: file.processingFormat),
      let converter = AVAudioConverter(from: file.processingFormat, to: format) else { fatalError("no format") }

let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
let analyzer = SpeechAnalyzer(modules: [transcriber])
try await analyzer.start(inputSequence: inputs)

func normal(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }

let clock = ContinuousClock()
let started = clock.now
func elapsed() -> Double { let d = clock.now - started; return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }

// Pace the file out in chunks, sleeping so each chunk is delivered when a microphone would have delivered it.
let feeder = Task {
    let chunkFrames = AVAudioFrameCount(file.processingFormat.sampleRate * chunkMilliseconds / 1000)
    var deliveredSeconds = 0.0
    while file.framePosition < file.length {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkFrames) else { break }
        try file.read(into: buffer, frameCount: chunkFrames)
        if buffer.frameLength == 0 { break }
        deliveredSeconds += Double(buffer.frameLength) / file.processingFormat.sampleRate
        let wait = deliveredSeconds - elapsed()
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / file.processingFormat.sampleRate) + 16
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { break }
        var consumed = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if converted.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: converted)) }
    }
    continuation.finish()
    try await analyzer.finalizeAndFinishThroughEndOfInput()
}

/// When each word (by order of first appearance) was first seen in any result.
var firstSeen: [(word: String, at: Double)] = []
var seenInSentence = 0
var arrivals: [Double] = []
var spoken: [(word: String, end: Double)] = []

for try await result in heardStream {
    let now = elapsed()
    arrivals.append(now)
    if ProcessInfo.processInfo.environment["LATENCY_VERBOSE"] != nil { print(String(format: "%6.1f", now), result.isFinal ? "FINAL" : "vol  ", String(result.text.characters).suffix(60)) }
    let words = String(result.text.characters).split(whereSeparator: \.isWhitespace)
    // Words beyond those already counted for this sentence are new. The last one may still be partial, so skip it until it is followed by another.
    // With LATENCY_COUNT_TAIL set, a word counts as soon as any part of it appears (the tracker prefix-matches the tail).
    let countTail = ProcessInfo.processInfo.environment["LATENCY_COUNT_TAIL"] != nil
    let complete = result.isFinal || countTail ? words.count : max(words.count - 1, 0)
    while seenInSentence < complete {
        firstSeen.append((normal(words[seenInSentence]), now))
        seenInSentence += 1
    }
    if result.isFinal {
        seenInSentence = 0
        for run in result.text.runs {
            guard let range = run.audioTimeRange else { continue }
            for word in String(result.text[run.range].characters).split(whereSeparator: \.isWhitespace) {
                spoken.append((normal(word), range.end.seconds))
            }
        }
    }
}
try await feeder.value

// Pair first-seen words with spoken times in order, tolerating words that were revised.
var delays: [Double] = []
var cursor = 0
for (word, end) in spoken {
    if let match = firstSeen[cursor...].prefix(6).firstIndex(where: { !$0.word.isEmpty && word.hasPrefix($0.word) }) {
        delays.append(firstSeen[match].at - end)
        cursor = match + 1
    }
}
delays.sort()
let gaps = zip(arrivals.dropFirst(), arrivals).map { $0 - $1 }.sorted()
func pick(_ values: [Double], _ q: Double) -> String { values.isEmpty ? "-" : String(format: "%.2f", values[min(Int(Double(values.count) * q), values.count - 1)]) }
print("chunk \(Int(chunkMilliseconds)) ms, \(fast): \(delays.count) words matched of \(spoken.count)")
print("  delay from end of word to first appearance (s): p10 \(pick(delays, 0.1))  p50 \(pick(delays, 0.5))  p90 \(pick(delays, 0.9))  max \(pick(delays, 0.999))")
print("  gap between results (s): p50 \(pick(gaps, 0.5))  p90 \(pick(gaps, 0.9))  max \(pick(gaps, 0.999))   results: \(arrivals.count)")
