import Foundation
@testable import TrackingKit

/// What the simulated speaker does, in order.
enum PerformanceAction: Sendable {
    /// Read the next `words` spoken script words.
    case read(words: Int, wpm: Double)
    /// Read until the speaker reaches display index `wordIndex`.
    case readUntil(wordIndex: Int, wpm: Double)
    /// Talk off-script for `seconds`, then resume where they left off.
    case adLib(seconds: Double, wpm: Double)
    /// Jump to the first spoken word at or after `to`.
    case skip(to: Int)
    /// Go back to the start of the sentence just read (or being read) and say it again.
    case repeatSentence
    case pause(seconds: Double)
}

struct PerformancePlan: Sendable {
    /// Where the speaker starts; the harness seeks the tracker here, as the user would by placing the prompter.
    var startWord = 0
    var actions: [PerformanceAction]
}

/// A model of a streaming recogniser, shaped after Apple SpeechTranscriber with volatile results:
/// the volatile hypothesis grows about one word per update, its last word is often a partial
/// ("$3" before "$39"), words are sometimes shown wrong and corrected, and finals arrive once per
/// sentence, after which the volatile hypothesis restarts empty.
struct RecognizerModel: Sendable {
    enum Delivery: Sendable {
        /// One update per visible change: how SpeechTranscriber delivers volatile results.
        case perWord
        /// Updates batched on a timer, for stress-testing burstier engines.
        case chunked(ClosedRange<Double>)
    }

    var substitutionRate = 0.035
    var deletionRate = 0.015
    var insertionRate = 0.01
    /// Seconds from the end of a spoken word until its full form is visible in the volatile hypothesis.
    var latencyMean = 0.45
    var latencyJitter = 0.15
    var delivery = Delivery.perWord
    /// Share of words of three or more characters first shown as a prefix while still being spoken.
    var partialRate = 0.4
    /// Share of words first shown as a wrong word in the volatile hypothesis and corrected later.
    var revisionRate = 0.1
    /// Share of words whose final form differs from the volatile one (tense or suffix change).
    var finalChangeRate = 0.03
    /// Delay from a sentence's last word appearing to the sentence being finalised.
    var finalizationDelay: ClosedRange<Double> = 0.4...1.2
    /// Probability that a number is written as digits ("$39") rather than spelled out.
    var digitsAsWrittenRate = 0.6
    /// Names and unusual words are misrecognised this many times more often than everyday words.
    var rareWordErrorMultiplier = 2.0

    var wordErrorRate: Double { substitutionRate + deletionRate + insertionRate }

    /// A recogniser with the given total word error rate, split 60% substitutions, 25% deletions, 15% insertions.
    static func wer(_ rate: Double) -> RecognizerModel {
        var model = RecognizerModel()
        model.substitutionRate = rate * 0.6
        model.deletionRate = rate * 0.25
        model.insertionRate = rate * 0.15
        return model
    }
}

enum SimEvent: Sendable {
    case transcript(TranscriptUpdate)
    case speaking(Bool)
}

enum Activity: Sendable, Equatable {
    case reading, adLib, silent
}

struct Disruption: Sendable {
    enum Kind: Sendable { case adLib, skip, repeatSentence }
    let kind: Kind
    let start: Double
    /// When the speaker starts the first script word after the disruption.
    var resumeTime: Double
    /// The display index of that word.
    var resumeWord: Int
    /// The speaker resumed in a different section from the one they left.
    var crossesSection = false
}

struct Simulation: Sendable {
    let startWord: Int
    let events: [(time: Double, event: SimEvent)]
    let truthSteps: [(time: Double, word: Int)]
    let activities: [(start: Double, end: Double, activity: Activity)]
    let disruptions: [Disruption]
    let endTime: Double

    /// The display index of the word the speaker is saying, or about to say, at `time`.
    func truth(at time: Double) -> Int {
        var low = 0, high = truthSteps.count - 1
        guard high >= 0, time >= truthSteps[0].time else { return startWord }
        while low < high {
            let mid = (low + high + 1) / 2
            if truthSteps[mid].time <= time { low = mid } else { high = mid - 1 }
        }
        return truthSteps[low].word
    }

    func activity(at time: Double) -> Activity {
        var low = 0, high = activities.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let span = activities[mid]
            if time < span.start { high = mid - 1 } else if time >= span.end { low = mid + 1 } else { return span.activity }
        }
        return .silent
    }
}

/// Turns a script, a performance plan and a recogniser model into a timed event stream plus ground truth.
struct SpeechSimulator {
    let fixture: Fixture
    let recognizer: RecognizerModel
    private var rng: SplitMix64

    private let meanSyllables: Double

    init(fixture: Fixture, recognizer: RecognizerModel, seed: UInt64) {
        self.fixture = fixture
        self.recognizer = recognizer
        rng = SplitMix64(seed: seed)
        let spoken = fixture.words.filter(\.isSpoken)
        let total = spoken.reduce(0) { $0 + Self.syllables($1.text, fixture.script.spokenForm.tokens($1.text)) }
        meanSyllables = Double(total) / Double(max(1, spoken.count))
    }

    private struct SpokenItem {
        var start: Double
        var end: Double
        /// What a perfect recogniser would write for this item (one or more words).
        var surface: [String]
        var sentence: Int
        var rare: Bool
    }

    private struct RecognizedWord {
        var partial: String?
        var partialTime: Double
        var wrong: String?
        var correctionTime: Double
        var appearTime: Double
        var volatileForm: String
        var finalForm: String
        var sentence: Int

        func visible(at time: Double) -> String? {
            if time >= appearTime {
                if let wrong, time < correctionTime { return wrong }
                return volatileForm
            }
            if let partial, time >= partialTime { return partial }
            return nil
        }
    }

    mutating func run(_ plan: PerformancePlan) -> Simulation {
        let words = fixture.words
        var items: [SpokenItem] = []
        var truth: [(Double, Int)] = [(0, plan.startWord)]
        var activities: [(start: Double, end: Double, activity: Activity)] = []
        var disruptions: [Disruption] = []
        var openDisruption: Int?
        var sentence = 0
        var clock = 0.5
        var cursor = nextSpoken(from: plan.startWord)
        var lastSpoken = max(plan.startWord - 1, 0)

        func readWord(wpm: Double) -> Bool {
            guard cursor < words.count else { return false }
            let index = cursor
            if let open = openDisruption {
                disruptions[open].resumeTime = clock
                disruptions[open].resumeWord = index
                openDisruption = nil
            }
            let text = words[index].text
            let tokens = fixture.script.spokenForm.tokens(text)
            // Each word, with the short gap after it, takes 60/wpm seconds on average, scaled by its syllables,
            // so "read at W wpm" means W words a minute of reading; sentence and paragraph pauses come on top.
            let gap = rng.uniform(0.02...0.08)
            let duration = max(0.12, (60 / wpm) * Double(Self.syllables(text, tokens)) / meanSyllables * rng.uniform(0.85...1.15) - gap)
            truth.append((clock, index))
            let rare = tokens.contains { !CommonWords.everyday.contains($0) }
            items.append(SpokenItem(start: clock, end: clock + duration, surface: surfaceForms(of: text), sentence: sentence, rare: rare))
            clock += duration
            truth.append((clock, index + 1))
            lastSpoken = index
            cursor = nextSpoken(from: index + 1)
            let endsSentence = fixture.sentenceStarts.contains(cursor) || cursor >= words.count
            if endsSentence { sentence += 1 }
            if fixture.paragraphStarts.contains(cursor) {
                clock += rng.uniform(0.6...1.1)
            } else if endsSentence {
                clock += rng.uniform(0.25...0.45)
            } else {
                clock += gap
            }
            return true
        }

        for action in plan.actions {
            switch action {
            case .read(let count, let wpm):
                let start = clock
                var read = 0
                while read < count, readWord(wpm: wpm) { read += 1 }
                activities.append((start, clock, .reading))
            case .readUntil(let target, let wpm):
                let start = clock
                while cursor < target, readWord(wpm: wpm) {}
                activities.append((start, clock, .reading))
            case .adLib(let seconds, let wpm):
                let start = clock
                openDisruption = disruptions.count
                disruptions.append(Disruption(kind: .adLib, start: start, resumeTime: .infinity, resumeWord: cursor))
                let near = lastSpoken
                while clock - start < seconds {
                    let phrase = adLibSentence(near: near)
                    for word in phrase {
                        let duration = 60 / wpm * rng.uniform(0.8...1.2)
                        items.append(SpokenItem(start: clock, end: clock + duration, surface: [word], sentence: sentence, rare: false))
                        clock += duration + rng.uniform(0.02...0.08)
                    }
                    sentence += 1
                    clock += rng.uniform(0.25...0.5)
                }
                activities.append((start, clock, .adLib))
            case .skip(let target):
                cursor = nextSpoken(from: target)
                truth.append((clock, cursor))
                openDisruption = disruptions.count
                let crosses = cursor < words.count && words[cursor].section != words[lastSpoken].section
                disruptions.append(Disruption(kind: .skip, start: clock, resumeTime: .infinity, resumeWord: cursor, crossesSection: crosses))
            case .repeatSentence:
                let start = fixture.sentenceStarts.last(where: { $0 <= lastSpoken }) ?? plan.startWord
                cursor = start
                truth.append((clock, cursor))
                openDisruption = disruptions.count
                disruptions.append(Disruption(kind: .repeatSentence, start: clock, resumeTime: .infinity, resumeWord: cursor))
            case .pause(let seconds):
                clock += seconds
            }
        }

        let endTime = clock + 3
        var events = recognize(items)
        events += voiceActivity(items)
        events.sort { $0.time < $1.time }
        return Simulation(
            startWord: plan.startWord,
            events: events,
            truthSteps: truth,
            activities: activities,
            disruptions: disruptions,
            endTime: endTime
        )
    }


    /// Vowel groups of the written word, or of its spoken form when it contains digits ("$39" is five).
    private static func syllables(_ text: String, _ tokens: [String]) -> Int {
        let source = text.contains(where: \.isNumber) ? tokens.joined(separator: " ") : text.lowercased()
        var count = 0
        var inVowel = false
        for ch in source {
            let vowel = "aeiouy".contains(ch)
            if vowel, !inVowel { count += 1 }
            inVowel = vowel
        }
        return max(1, count)
    }

    private func nextSpoken(from index: Int) -> Int {
        var i = max(index, 0)
        while i < fixture.words.count, !fixture.words[i].isSpoken { i += 1 }
        return i
    }

    /// How a recogniser writes one display word: usually as displayed, numbers sometimes spelled out,
    /// contractions sometimes expanded.
    private mutating func surfaceForms(of text: String) -> [String] {
        if text.contains(where: \.isNumber) {
            return rng.chance(recognizer.digitsAsWrittenRate) ? [text] : fixture.script.spokenForm.tokens(text)
        }
        if text.contains("'"), rng.chance(0.15) {
            return fixture.script.spokenForm.tokens(text)
        }
        return [text]
    }

    private static let genericPhrases = [
        "so", "you know", "I mean", "honestly", "let me tell you a quick story", "when I was starting out",
        "this is something people ask me all the time", "and that's really the point", "anyway", "where was I",
        "okay", "the thing is", "I think", "we talked about this last week", "just to give you some context",
        "it's kind of funny actually", "my co-founder always says", "between you and me", "if you remember one thing",
        "a customer told me", "to be fair", "that was a surprise", "I wasn't expecting that",
        "we tried a bunch of things", "it didn't work at first", "and then it clicked", "anyway back to it",
        "sorry I lost my train of thought", "this reminds me of something", "bear with me for a second",
        "here's what I mean", "it sounds obvious but", "most people miss this", "we learned that the hard way",
        "I'll come back to that", "for what it's worth", "the short version is", "let me put it another way",
        "that's a great question", "thank you so much", "and so on", "right",
    ]

    /// Off-script talk that is on-topic: generic phrases mixed with one-to-three-word fragments of the
    /// script, because real ad-libs reuse the script's vocabulary and that is what tempts a tracker to jump.
    private mutating func adLibSentence(near index: Int) -> [String] {
        var words: [String] = []
        for _ in 0..<rng.int(2..<5) {
            if rng.chance(0.35) {
                let spoken = fixture.words.indices.filter { fixture.words[$0].isSpoken }
                var start = rng.pick(spoken)
                if rng.chance(0.5) {
                    let local = spoken.filter { abs($0 - index) < 150 }
                    if !local.isEmpty { start = rng.pick(local) }
                }
                var taken = 0
                var i = start
                let length = rng.int(1..<4)
                while taken < length, i < fixture.words.count {
                    if fixture.words[i].isSpoken {
                        words.append(fixture.words[i].text)
                        taken += 1
                    }
                    i += 1
                }
            } else {
                words += rng.pick(Self.genericPhrases).split(separator: " ").map(String.init)
            }
        }
        return words
    }

    private static let insertions = ["the", "a", "and", "uh", "I", "so", "it", "that", "um", "like"]
    private static let confusions = [
        "the", "a", "and", "in", "it", "that", "this", "for", "to", "was", "is", "we", "they", "there", "their",
        "then", "than", "when", "what", "one", "won", "new", "knew", "right", "write", "four", "for", "two",
        "too", "by", "buy", "hear", "here", "week", "weak", "plan", "plant", "team", "teen", "price", "prize",
    ]

    private mutating func substitute(_ word: String) -> String {
        let lower = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
        let roll = rng.unit()
        if roll < 0.4, lower.count >= 4, lower.allSatisfy(\.isLetter) {
            return suffixChange(lower)
        }
        if roll < 0.7, lower.count >= 3 {
            var chars = Array(lower)
            let position = rng.int(1..<chars.count)
            chars[position] = rng.pick(Array("aeioustrnl"))
            return String(chars)
        }
        if rng.chance(0.5) {
            return rng.pick(Self.confusions)
        }
        return rng.pick(fixture.words.filter(\.isSpoken)).text
    }

    private mutating func suffixChange(_ word: String) -> String {
        for suffix in ["ing", "ed", "es", "s"] where word.hasSuffix(suffix) && word.count > suffix.count + 2 {
            return String(word.dropLast(suffix.count))
        }
        return word + rng.pick(["s", "ed", "ing"])
    }

    private mutating func recognize(_ items: [SpokenItem]) -> [(time: Double, event: SimEvent)] {
        var recognized: [RecognizedWord] = []
        var lastAppear = 0.0
        for item in items {
            var outputs: [String] = []
            let multiplier = item.rare ? recognizer.rareWordErrorMultiplier : 1
            for word in item.surface {
                let roll = rng.unit()
                if roll < recognizer.deletionRate * multiplier { continue }
                if roll < (recognizer.deletionRate + recognizer.substitutionRate) * multiplier {
                    outputs.append(substitute(word))
                } else {
                    outputs.append(word)
                }
                if rng.chance(recognizer.insertionRate) { outputs.append(rng.pick(Self.insertions)) }
            }
            let latency = min(max(rng.gaussian(mean: recognizer.latencyMean, deviation: recognizer.latencyJitter), 0.12),
                              recognizer.latencyMean + 4 * recognizer.latencyJitter)
            for output in outputs {
                let appear = max(item.end + latency, lastAppear + 0.02)
                lastAppear = appear
                var word = RecognizedWord(partial: nil, partialTime: appear, wrong: nil, correctionTime: appear,
                                          appearTime: appear, volatileForm: output, finalForm: output, sentence: item.sentence)
                let previousAppear = recognized.last?.appearTime ?? 0
                if output.count >= 3, rng.chance(recognizer.partialRate) {
                    let length = max(1, Int(Double(output.count) * rng.uniform(0.3...0.7)))
                    word.partial = String(output.prefix(length))
                    word.partialTime = max(previousAppear + 0.01, appear - rng.uniform(0.1...0.25))
                }
                if rng.chance(recognizer.revisionRate) {
                    word.wrong = substitute(output)
                    word.correctionTime = appear + rng.uniform(0.3...0.8)
                }
                if rng.chance(recognizer.finalChangeRate), output.count >= 4, output.allSatisfy(\.isLetter) {
                    word.finalForm = suffixChange(output)
                }
                recognized.append(word)
            }
        }

        // Sentences finalise in order, each some time after its last word appears.
        var finalTimes: [Int: Double] = [:]
        var lastFinal = 0.0
        for word in recognized {
            finalTimes[word.sentence] = max(finalTimes[word.sentence] ?? 0, word.appearTime, word.correctionTime)
        }
        for sentence in finalTimes.keys.sorted() {
            let time = max(finalTimes[sentence]! + rng.uniform(recognizer.finalizationDelay), lastFinal + 0.05)
            finalTimes[sentence] = time
            lastFinal = time
        }

        var changeTimes: [Double] = []
        for word in recognized {
            changeTimes.append(word.appearTime)
            if word.partial != nil { changeTimes.append(word.partialTime) }
            if word.wrong != nil { changeTimes.append(word.correctionTime) }
        }
        changeTimes += finalTimes.values
        changeTimes.sort()

        var emissionTimes: [Double]
        switch recognizer.delivery {
        case .perWord:
            emissionTimes = changeTimes
        case .chunked(let interval):
            emissionTimes = []
            var t = (changeTimes.first ?? 0) + rng.uniform(interval)
            let last = (changeTimes.last ?? 0) + interval.upperBound
            while t <= last {
                emissionTimes.append(t)
                t += rng.uniform(interval)
            }
        }

        var events: [(time: Double, event: SimEvent)] = []
        var finalizedCount = 0
        var lastVolatile: [String] = []
        for time in emissionTimes {
            var newlyFinal: [String] = []
            while finalizedCount < recognized.count, let final = finalTimes[recognized[finalizedCount].sentence], final <= time {
                newlyFinal.append(recognized[finalizedCount].finalForm)
                finalizedCount += 1
            }
            var volatile: [String] = []
            for word in recognized[finalizedCount...] {
                guard let form = word.visible(at: time) else { break }
                volatile.append(form)
            }
            switch recognizer.delivery {
            case .perWord:
                if !newlyFinal.isEmpty {
                    events.append((time, .transcript(TranscriptUpdate(finalized: newlyFinal, volatile: []))))
                    lastVolatile = []
                }
                if volatile != lastVolatile {
                    events.append((time + 0.001, .transcript(TranscriptUpdate(volatile: volatile))))
                    lastVolatile = volatile
                }
            case .chunked:
                if !newlyFinal.isEmpty || volatile != lastVolatile {
                    events.append((time, .transcript(TranscriptUpdate(finalized: newlyFinal, volatile: volatile))))
                    lastVolatile = volatile
                }
            }
        }
        return events
    }

    /// Voice activity: on 50 ms after speech starts, off 250 ms after a silence of at least half a second begins.
    private func voiceActivity(_ items: [SpokenItem]) -> [(time: Double, event: SimEvent)] {
        var events: [(time: Double, event: SimEvent)] = []
        var regionStart: Double?
        var regionEnd = 0.0
        for item in items {
            if regionStart != nil, item.start - regionEnd < 0.5 {
                regionEnd = item.end
                continue
            }
            if regionStart != nil { events.append((regionEnd + 0.25, .speaking(false))) }
            regionStart = item.start
            regionEnd = item.end
            events.append((item.start + 0.05, .speaking(true)))
        }
        if regionStart != nil { events.append((regionEnd + 0.25, .speaking(false))) }
        return events
    }
}
