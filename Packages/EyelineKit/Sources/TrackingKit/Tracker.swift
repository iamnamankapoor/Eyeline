import Foundation

/// Thresholds for the tracker. Counts of "tokens" are spoken tokens ("$39" is three); counts of "words"
/// are display words. The defaults were tuned on the evaluation harness in TrackingKitTests.
public struct TrackerConfig: Sendable {
    /// Recent heard tokens aligned on every update. Sixteen is about six seconds of speech: enough context
    /// for continuous reading to outscore a coincidental match nearby, short enough that ad-lib talk soon
    /// leaves it.
    public var tailLength = 16
    /// How far behind the cursor the alignment window starts, so the heard tail can line up with the words
    /// already read. It must exceed `tailLength` plus a few recogniser insertions.
    public var windowBehind = 24
    /// Script tokens that may be skipped between matched words while still counting as continuous reading:
    /// the recogniser drops a word or two, and speakers skip a filler word. Three tokens covers a spelled-out
    /// number ("$39") dropped whole. A wider gap is a skip and must go through re-acquisition.
    public var maxBridge = 3
    /// Matches this many tokens behind the cursor count as the speaker re-reading the last phrase: the
    /// prompter holds instead of declaring them lost. About two words of stumbling and restarting.
    public var holdBack = 6
    /// Unmatched heard tokens allowed after the last match before the newest speech counts as off-script.
    /// One, so a single misrecognised or filler word does not break tracking but two in a row do.
    public var maxTrailingUnmatched = 1
    /// Seconds of speech with no match before the state becomes `.waiting` (product spec T3).
    public var waitAfter: TimeInterval = 1.5
    /// Two deliveries of new words less than this many seconds apart mean the speaker talked between them, even
    /// if the level gate reported silence: a quiet talker can stay under the gate while every word is
    /// transcribed. One second is the gap between a recogniser's bursts.
    public var heardSpeechGap: TimeInterval = 1.0
    /// Re-acquisition in the current section needs this many matched words (architecture doc).
    public var sameSectionWords = 4
    /// ... and this much evidence weight. Specific words weigh 1, function words and the script's most
    /// repeated words 0.5, so four words must include at least two specific ones. That stops ad-libs made
    /// of common phrases ("and that's what we") from moving the prompter.
    public var sameSectionWeight = 3.0
    /// Re-acquisition in another section needs this many matched words, and the match must be unique (T7).
    public var otherSectionWords = 6
    /// Weight for a jump to another section: at least three specific words among six.
    public var otherSectionWeight = 4.5
    /// Forward moves of up to this many tokens use the same-section bar even when they cross into the next
    /// section. Skipping ahead to the next heading is the commonest skip, and at six words it cannot be followed
    /// within the three-second target; the cross-section bar (T7) still applies to every move backwards and to
    /// every move further ahead. 160 tokens is about one and a half paragraphs. Set to 0 for strict T7.
    public var nearAheadTokens = 160
    /// While still tracking, a unique match this long moves the prompter anywhere without waiting first.
    /// Eight words is about three seconds of verbatim script: ad-libs do not produce that by accident.
    public var overwhelmingWords = 8
    /// ... with at least four of the eight specific words.
    public var overwhelmingWeight = 6.0
    /// While tracking, a same-section move shorter than this many words must be seen on two consecutive
    /// updates before it is taken, so a volatile hypothesis that is revised away cannot cause a jump.
    public var unconfirmedMoveWords = 6
    /// While tracking, same-section moves are considered only this many tokens either side of the cursor
    /// (about a paragraph and a half): enough to follow a repeated sentence or a skipped paragraph.
    public var trackingMoveRadius = 120
    /// Recogniser errors tolerated inside a re-acquisition run. One: at 5 to 10% word error rate a clean
    /// run of four takes noticeably longer to arrive than a run of five with one error.
    public var runErrors = 1
    /// Seconds within which a proposed move must be confirmed, about two updates' worth of new words.
    public var confirmationWindow: TimeInterval = 1.5

    public init() {}

    public static let `default` = TrackerConfig()
}

/// Follows a speaker through a script from streaming recogniser output.
///
/// A reducer over three phases. Every input is first turned into `Evidence` about where the newest speech
/// sits relative to the cursor; the evidence then drives the phase change and any move.
public struct Tracker: Sendable {
    public private(set) var snapshot: TrackerSnapshot

    private let script: PreparedScript
    private let config: TrackerConfig
    private var matcher: WordMatcher
    private var heard = HeardWords()
    private var phase = Phase.idle
    /// Tokens already spoken: the position in token space.
    private var cursor = 0
    private var speaking = false
    /// When the recogniser last delivered more words than it had before.
    private var lastDelivery = -TimeInterval.infinity
    /// The end of the speech already counted in `unsupportedSpeech`.
    private var speechCountedUntil = -TimeInterval.infinity
    private var clock: TimeInterval?
    /// Speech time since the newest speech last matched the script near the cursor.
    private var unsupportedSpeech: TimeInterval = 0
    /// A word that does not fit the current place has been heard since it last matched. Without one, a
    /// silent recogniser (a long number still being spoken) is not taken as the speaker leaving the script.
    private var heardUnmatched = false
    private var pending: PendingMove?
    /// Heard position of the newest word that confirmed the current place.
    private var supportedThrough = -1
    /// Heard positions the current place explains, and where that explanation ends, from the last local alignment.
    private var localExplains: (first: Int, mask: UInt64, end: Int?) = (0, 0, nil)
    /// End of the last alignment that matched at the cursor; where the tentative word is checked.
    private var alignedEnd: Int?
    private var confidence = 0.0
    /// A seek reports the requested word until the speaker moves on, even when it is an unspoken cue.
    private var seekAnchor: (cursor: Int, word: Int)?

    private enum Phase {
        case idle, tracking, waiting
    }

    /// What the newest speech says about the speaker's place.
    private enum Evidence {
        case nothingNew
        /// The speech continues from the cursor to `end`, through heard position `heardThrough`.
        case progress(end: Int, quality: Double, heardThrough: Int)
        /// The speech matches at or just behind the cursor, through heard position `heardThrough`.
        case inPlace(quality: Double, heardThrough: Int)
        /// The speech matched at the cursor until its newest word, which did not match: a misheard word,
        /// or the first word of something else. The next word decides.
        case unclear
        /// The speech does not match near the cursor; these are the places it does match.
        case elsewhere([Relocation])
        /// Only the word still being recognised changed, away from the current place: a chance to complete a
        /// move elsewhere, but no new sign that the speaker has left.
        case reconsider([Relocation])
    }

    private struct PendingMove {
        var move: Relocation
        var heardCount: Int
        var time: TimeInterval
    }

    public init(script: PreparedScript, config: TrackerConfig = .default) {
        self.script = script
        self.config = config
        matcher = WordMatcher(vocabulary: script.vocabulary)
        snapshot = TrackerSnapshot(position: 0, state: .idle, confidence: 0, didJump: false)
    }

    @discardableResult
    public mutating func ingest(_ update: TranscriptUpdate, at time: TimeInterval) -> TrackerSnapshot {
        elapse(to: time)
        var jumped = false
        let heardBefore = heard.stableCount + heard.tentative.count
        let change = heard.apply(update, form: script.spokenForm, matcher: &matcher)
        if heard.stableCount + heard.tentative.count > heardBefore {
            if time - lastDelivery <= config.heardSpeechGap { countSpeech(from: lastDelivery, to: time) }
            lastDelivery = time
        }
        switch change {
        case .none:
            break
        case .tentative:
            jumped = respond(to: assessTentative(), at: time)
        case .stable:
            jumped = respond(to: assess(), at: time)
        }
        jumped = enterWaitingIfDue(at: time) || jumped
        return publish(didJump: jumped)
    }

    @discardableResult
    public mutating func setSpeaking(_ speaking: Bool, at time: TimeInterval) -> TrackerSnapshot {
        elapse(to: time)
        self.speaking = speaking
        return publish(didJump: enterWaitingIfDue(at: time))
    }

    @discardableResult
    public mutating func tick(at time: TimeInterval) -> TrackerSnapshot {
        elapse(to: time)
        return publish(didJump: enterWaitingIfDue(at: time))
    }

    /// Re-anchors at `wordIndex`, as after "I'm here". Words heard before the seek, including ones still
    /// to be finalised, are ignored.
    @discardableResult
    public mutating func seek(to wordIndex: Int, at time: TimeInterval) -> TrackerSnapshot {
        elapse(to: time)
        let target = min(max(wordIndex, 0), script.words.count)
        let moved = target != snapshot.position
        cursor = script.cursor(forWord: target)
        seekAnchor = (cursor, target)
        heard.forgetAll()
        alignedEnd = cursor
        localExplains = (0, 0, nil)
        phase = .tracking
        unsupportedSpeech = 0
        heardUnmatched = false
        pending = nil
        return publish(didJump: moved)
    }

    // MARK: - Reducer

    private mutating func elapse(to time: TimeInterval) {
        if let last = clock, time > last, speaking {
            countSpeech(from: last, to: time)
        }
        clock = max(clock ?? time, time)
    }

    /// Speech is what the level gate hears and what the recogniser transcribes; each moment counts once.
    private mutating func countSpeech(from start: TimeInterval, to end: TimeInterval) {
        unsupportedSpeech += max(0, end - max(start, speechCountedUntil))
        speechCountedUntil = max(speechCountedUntil, end)
    }

    /// Returns true when the cursor jumped.
    private mutating func respond(to evidence: Evidence, at time: TimeInterval) -> Bool {
        switch evidence {
        case .nothingNew:
            return false
        case .unclear:
            heardUnmatched = true
            return false
        case .progress(let end, let quality, let heardThrough):
            if end > cursor { move(to: end) }
            supportedThrough = max(supportedThrough, heardThrough)
            settle(confidence: quality)
            return false
        case .inPlace(let quality, let heardThrough):
            supportedThrough = max(supportedThrough, heardThrough)
            settle(confidence: quality)
            return false
        case .elsewhere(let candidates):
            heardUnmatched = true
            if phase == .tracking { confidence *= 0.8 }
            return consider(candidates, at: time)
        case .reconsider(let candidates):
            return consider(candidates, at: time)
        }
    }

    private mutating func settle(confidence quality: Double) {
        phase = .tracking
        unsupportedSpeech = 0
        heardUnmatched = false
        pending = nil
        confidence = quality
    }

    private mutating func enterWaitingIfDue(at time: TimeInterval) -> Bool {
        guard phase != .waiting, heardUnmatched, unsupportedSpeech >= config.waitAfter else { return false }
        phase = .waiting
        confidence = min(confidence, 0.2)
        // The waiting rules are looser, so what was already heard may now be enough to re-find the speaker.
        return consider(relocations(), at: time)
    }

    /// Only a place that explains the speech better than every other place, the current one included, can
    /// be moved to. A phrase the script repeats ("thank you", "the rule of 72") moves nothing until the next
    /// word tells its occurrences apart: a wrong guess costs more than the half second of waiting.
    private mutating func consider(_ candidates: [Relocation], at time: TimeInterval) -> Bool {
        let local = (cursor - config.holdBack)...(cursor + config.maxBridge)
        guard let move = candidates.first(where: \.unique), !local.contains(move.target),
              agreesWithHere(move) || move.matchedTokens >= explainedHere(move.heardStart...move.heardEnd) + 2,
              let confirmed = admission(of: move) else {
            if let pending, time - pending.time > config.confirmationWindow { self.pending = nil }
            return false
        }
        if confirmed || confirms(move, at: time) {
            return jump(to: move)
        }
        pending = PendingMove(move: move, heardCount: heard.stableCount, time: time)
        return false
    }

    /// The move lands where the local alignment ends: the same explanation of the speech, reached through more
    /// recogniser errors than local progress accepts.
    private func agreesWithHere(_ move: Relocation) -> Bool {
        localExplains.end.map { abs($0 - move.target) <= 2 } ?? false
    }

    /// Heard tokens in `span` that the current place already explains. A move must explain the same speech
    /// better, by two tokens, or an ad-lib word that happens to continue a phrase found elsewhere would win.
    private func explainedHere(_ span: ClosedRange<Int>) -> Int {
        var count = 0
        for position in span {
            let bit = position - localExplains.first
            if bit >= 0, bit < 64, localExplains.mask & (1 << UInt64(bit)) != 0 { count += 1 }
        }
        return count
    }

    /// Whether the phase's evidence bar admits `move`: nil if not, false if it needs confirming by the next
    /// update, true if it can be taken now.
    private func admission(of move: Relocation) -> Bool? {
        let sections: Set<Int> = [script.section(ofToken: cursor - 1), script.section(ofToken: cursor)]
        let distance = move.target - cursor
        let nearby = sections.contains(move.section) || (distance > 0 && distance <= config.nearAheadTokens)
        switch phase {
        case .idle, .waiting:
            let enough = nearby
                ? move.words >= config.sameSectionWords && move.weight >= config.sameSectionWeight
                : move.words >= config.otherSectionWords && move.weight >= config.otherSectionWeight
            return enough ? true : nil
        case .tracking:
            if move.words >= config.overwhelmingWords, move.weight >= config.overwhelmingWeight { return true }
            guard nearby, abs(distance) <= config.trackingMoveRadius, move.errors == 0,
                  move.words >= config.sameSectionWords, move.weight >= config.sameSectionWeight else { return nil }
            return move.words >= config.unconfirmedMoveWords
        }
    }

    /// A move is confirmed when the previous update proposed the same place, allowing for the words heard since.
    private func confirms(_ move: Relocation, at time: TimeInterval) -> Bool {
        guard let pending, time - pending.time <= config.confirmationWindow else { return false }
        let newWords = heard.stableCount - pending.heardCount
        let advance = move.target - pending.move.target
        return newWords > 0 && advance >= 0 && advance <= newWords + 2
    }

    private mutating func jump(to move: Relocation) -> Bool {
        let before = snapshot.position
        self.move(to: move.target)
        alignedEnd = move.target
        localExplains = (0, 0, nil)
        heard.forget(before: move.heardStart)
        settle(confidence: min(1, Double(move.words) / 8))
        return script.wordPosition(forCursor: cursor) != before
    }

    private mutating func move(to newCursor: Int) {
        cursor = min(max(newCursor, 0), script.tokenCount)
        seekAnchor = nil
    }

    private mutating func publish(didJump: Bool) -> TrackerSnapshot {
        let position = if let seekAnchor, seekAnchor.cursor == cursor {
            seekAnchor.word
        } else {
            script.wordPosition(forCursor: cursor)
        }
        let state: TrackingState = switch phase {
        case .idle: .idle
        case .tracking: .tracking
        case .waiting: .waiting
        }
        snapshot = TrackerSnapshot(position: position, state: state, confidence: confidence, didJump: didJump)
        return snapshot
    }

    // MARK: - Evidence

    private mutating func assess() -> Evidence {
        let (tail, first) = heard.stableTail(limit: config.tailLength)
        guard !tail.isEmpty, script.tokenCount > 0 else { return .nothingNew }
        let window = max(0, cursor - config.windowBehind)..<min(script.tokenCount, cursor + tail.count + config.maxBridge + 2)
        let ends = max(0, cursor - config.holdBack)...window.upperBound
        let local = window.isEmpty ? nil : LocalAlignment.align(
            heard: tail, script: script, window: window, ends: ends, cursor: cursor,
            maxBridge: config.maxBridge, matcher: &matcher
        )
        localExplains = (first, local?.matchedHeard ?? 0, local?.end)
        if let local {
            let quality = min(1, 0.4 + 0.1 * Double(local.segmentMatches))
            if local.end > cursor, local.trailingUnmatched <= config.maxTrailingUnmatched {
                // A lone function word after two or more skipped script words is as likely a coincidence as
                // progress, and no sign of leaving either: the next word decides.
                if local.finalRunGap >= 2, local.finalRunMatches < 2, local.finalRunWeight < 1 { return .nothingNew }
                if continuesReading(local) {
                    alignedEnd = local.end
                    return .progress(end: extendTentatively(from: local.end), quality: quality, heardThrough: first + local.lastHeard)
                }
            } else if local.end <= cursor, local.end >= cursor - config.holdBack, local.segmentMatches >= 2 {
                if local.trailingUnmatched == 0 {
                    alignedEnd = local.end
                    let end = extendTentatively(from: local.end)
                    if end > cursor { return .progress(end: end, quality: quality, heardThrough: heard.stableCount) }
                    // Words that already confirmed this place (a final repeating the volatile text) are not new support.
                    let heardThrough = first + local.lastHeard
                    return heardThrough > supportedThrough ? .inPlace(quality: quality, heardThrough: heardThrough) : .nothingNew
                }
                if local.trailingUnmatched <= config.maxTrailingUnmatched {
                    return .unclear
                }
            }
        }
        alignedEnd = nil
        return .elsewhere(relocations())
    }

    /// Whether an alignment ending past the cursor is the speaker reading on from it.
    private mutating func continuesReading(_ local: LocalAlignment) -> Bool {
        // The matched stretch runs through the cursor: plain reading.
        if local.segmentStart < cursor { return true }
        // Resuming exactly at the held word, after silence or an ad-lib.
        let confirmedByTentative = local.trailingUnmatched == 0 && tentativeConfirms(at: local.end)
        if (cursor - 1...cursor).contains(local.segmentStart), local.segmentMatches + (confirmedByTentative ? 1 : 0) >= 2 {
            return true
        }
        // Resuming a word or two later needs at least one specific word: "here's what I mean" must not
        // pass for "here's what I'd suggest".
        return local.segmentStart <= cursor + config.maxBridge && local.segmentMatches >= 2 && local.segmentWeight >= 2
    }

    /// Only the word still being recognised changed: it can confirm the next expected words after the last
    /// supported alignment, and nothing else.
    private mutating func assessTentative() -> Evidence {
        // Off the current place, the word just completed may be the one that makes a run elsewhere long enough.
        guard let alignedEnd else { return .reconsider(relocations()) }
        let end = extendTentatively(from: alignedEnd)
        return end > cursor ? .progress(end: end, quality: confidence, heardThrough: heard.stableCount) : .nothingNew
    }

    private mutating func relocations() -> [Relocation] {
        let (tail, first) = heard.stableTail(limit: config.tailLength)
        return RelocationSearch.candidates(heard: tail, firstPosition: first, tentative: heard.tentative,
                                           script: script, maxErrors: config.runErrors, matcher: &matcher)
    }

    /// The word still being recognised is complete and is the next script word.
    private mutating func tentativeConfirms(at position: Int) -> Bool {
        guard let first = heard.tentative.first, position < script.tokenCount else { return false }
        return matcher.match(first, script.tokens[position]) != .none
    }

    /// The word still being recognised may confirm the next expected words, never anything else.
    private mutating func extendTentatively(from end: Int) -> Int {
        var position = end
        let tentative = heard.tentative
        for (index, id) in tentative.enumerated() where position < script.tokenCount {
            let expected = script.tokens[position]
            let isLast = index == tentative.count - 1
            guard matcher.match(id, expected) != .none || (isLast && matcher.isPartial(id, of: expected)) else { break }
            position += 1
        }
        return position
    }
}
