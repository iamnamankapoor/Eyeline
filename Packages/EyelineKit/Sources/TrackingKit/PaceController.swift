import Foundation

public struct PaceConfig: Sendable {
    /// 150 words a minute, a typical presenting pace, used until the speaker's own pace is measured and in
    /// paced mode before any measurement.
    public var defaultWordsPerSecond = 2.5
    /// Measured pace is clamped to 60 to 300 words a minute: outside that range the measurement is an
    /// artefact of a jump or a burst, not a speaker.
    public var minimumWordsPerSecond = 1.0
    /// Upper clamp of the measured pace; see `minimumWordsPerSecond`.
    public var maximumWordsPerSecond = 5.0
    /// Time constant over which the display converges on a correction (architecture doc: about 300 ms).
    public var convergenceTime: TimeInterval = 0.3
    /// Seconds the display leads the last committed position while the speaker talks, to cancel the
    /// recogniser's delay so the highlight sits on the word being spoken rather than the last one recognised.
    /// SpeechTranscriber with fast results shows a word a median 0.70 s after it is spoken (p90 0.99 s),
    /// measured in real time on a synthesised voice.
    public var recognizerDelay: TimeInterval = 0.70
    /// The display never runs more than this many words past the committed position plus the lead, so
    /// when the speaker goes off-script the text stops within a word or two of where they left it.
    public var maxLeadBeyondCommit = 1.5
    /// Seconds of reading over which the pace is measured: long enough to smooth bursty commits, short
    /// enough to follow a speaker who speeds up.
    public var paceWindow: TimeInterval = 6
    /// Fastest catch-up speed, so a large correction scrolls quickly but stays readable.
    public var maxCatchUpWordsPerSecond = 12.0

    public init() {}

    public static let `default` = PaceConfig()
}

/// Turns bursty, delayed tracker commits into a smooth display position.
///
/// The display moves at the estimated pace while the speaker talks; each commit nudges the speed, as a
/// phase-locked loop does, so the display converges on the commit instead of jumping to it. In silence or
/// while waiting it stops predicting at once but still converges on the commits, which arrive up to a second
/// after the words were spoken.
public struct PaceController: Sendable {
    private let config: PaceConfig
    private var displayed: Double
    private var time: TimeInterval?
    private var moving = false
    private var paced = false
    private var committed: Double
    /// Seconds spent speaking while tracking; the pace and the prediction run on this clock so pauses
    /// and ad-libs neither slow the pace estimate nor push the prediction ahead.
    private var readingClock = 0.0
    private var readingClockAtCommit = 0.0
    private var rate: Double
    private var history: [(clock: Double, position: Double)] = []

    public init(config: PaceConfig = .default, startPosition: Double = 0) {
        self.config = config
        displayed = startPosition
        committed = startPosition
        rate = config.defaultWordsPerSecond
    }

    public var wordsPerSecond: Double { rate }

    public mutating func observe(_ snapshot: TrackerSnapshot, speaking: Bool, at time: TimeInterval) {
        paced = false
        integrate(to: time)
        moving = speaking && snapshot.state != .waiting
        let position = Double(snapshot.position)
        if snapshot.didJump {
            displayed = position
            committed = position
            readingClockAtCommit = readingClock
            history.removeAll()
            return
        }
        guard position != committed else { return }
        if position > committed {
            history.append((readingClock, position))
            history.removeAll { readingClock - $0.clock > config.paceWindow }
            updateRate()
        }
        committed = position
        readingClockAtCommit = readingClock
    }

    /// Fractional word index for rendering: continuous except when a snapshot has `didJump`.
    public mutating func position(at time: TimeInterval) -> Double {
        integrate(to: time)
        return displayed
    }

    /// Paced mode (no recogniser): advance at the estimated or default pace only while speaking.
    public mutating func advanceWithoutTracking(speaking: Bool, at time: TimeInterval) {
        paced = true
        integrate(to: time)
        moving = speaking
    }

    private mutating func updateRate() {
        guard let first = history.first, let last = history.last else { return }
        let span = last.clock - first.clock
        let words = last.position - first.position
        guard span >= 2, words >= 3 else { return }
        let measured = min(max(words / span, config.minimumWordsPerSecond), config.maximumWordsPerSecond)
        // Each measurement moves the pace 30% of the way: one burst nudges it, a real change of pace
        // carries it within a few seconds.
        rate += 0.3 * (measured - rate)
    }

    private mutating func integrate(to target: TimeInterval) {
        guard let last = time else {
            time = target
            return
        }
        guard target > last else { return }
        let total = target - last
        let steps = max(1, min(400, Int((total * 240).rounded(.up))))
        let dt = total / Double(steps)
        for _ in 0..<steps { step(dt) }
        time = target
    }

    private mutating func step(_ dt: Double) {
        if paced {
            if moving { displayed += rate * dt }
            return
        }
        // Speaking: aim at the predicted spoken word. Otherwise aim at the commit itself, never past it: nothing
        // more is being said, but the words already said are still being recognised.
        let target: Double, ceiling: Double
        if moving {
            readingClock += dt
            let lead = rate * config.recognizerDelay
            ceiling = committed + lead + config.maxLeadBeyondCommit
            target = min(committed + lead + rate * (readingClock - readingClockAtCommit), ceiling)
        } else {
            target = committed
            ceiling = committed
        }
        let velocity = min(max(rate + (target - displayed) / config.convergenceTime, 0), config.maxCatchUpWordsPerSecond)
        displayed = max(displayed, min(displayed + velocity * dt, ceiling))
    }
}
