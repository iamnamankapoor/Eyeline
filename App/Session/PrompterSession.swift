import Foundation
import Observation
import QuartzCore
import ScriptKit
import TrackingKit

/// One run of the prompter: which script, where in it, and how it is moving.
@Observable
final class PrompterSession {
    enum Mode: String, CaseIterable, Identifiable {
        /// Follows the words being spoken.
        case tracking
        /// Scrolls while the speaker is talking, at their pace.
        case paced
        case fixed
        case manual

        var id: String { rawValue }
        var label: String {
            switch self {
            case .tracking: "Follow my words"
            case .paced: "Scroll while I speak"
            case .fixed: "Fixed speed"
            case .manual: "Manual"
            }
        }
        /// One line for Settings and the menu bar.
        var explanation: String {
            switch self {
            case .tracking: "Follows the words you say, and waits while you go off script."
            case .paced: "Moves while you talk and stops when you pause."
            case .fixed: "Moves at a steady speed that you set."
            case .manual: "Moves only when you scroll or use a shortcut."
            }
        }
        var usesMicrophone: Bool { self == .tracking || self == .paced }
    }

    /// What the indicator in the prompter says.
    enum Status: Equatable {
        case paused
        /// The microphone and the speech model are starting. The first time, the model may need to download.
        case preparing
        case tracking
        /// Listening, but what is being said is not in the script here. The prompter holds still.
        case waiting
        case listening
        case fixed
        /// A voice mode is chosen but voice is not working, so the prompter scrolls at the fixed speed.
        case voiceOff
        case manual
        case finished

        var label: String {
            switch self {
            case .paused: "Paused"
            case .preparing: "Getting ready"
            case .tracking: "Following you"
            case .waiting: "Waiting for you"
            case .listening: "Listening"
            case .fixed: "Fixed speed"
            case .voiceOff: "Fixed speed, voice is off"
            case .manual: "Manual"
            case .finished: "End"
            }
        }
    }

    /// Whether the microphone and recogniser are running for this session.
    enum VoiceState: Equatable {
        case off
        case preparing
        case listening
        /// Voice was wanted and failed. The prompter falls back to the fixed speed and says why.
        case unavailable(SpeechEngineError)
    }

    /// Moments that show what Eyeline does. The introduction ticks itself off from these.
    enum Milestone: Hashable, CaseIterable {
        /// The prompter moved with the speaker's words.
        case followedVoice
        /// The speaker talked off script and the prompter held still.
        case heldOffScript
        /// The speaker skipped part of the script and the prompter found them.
        case foundPlace
    }

    /// How the shown card or section last changed, so the prompter can show the change the right way.
    enum Move: Equatable {
        /// The next or previous card, in order.
        case step
        /// Straight to a card: a number key, the quick-jump field, a menu, a pinned card.
        case jump
        /// The speaker's words landed in another card.
        case voice
        case back
    }

    private(set) var script: Script
    /// The pinned cards that can be brought up during this session. Nil when there are none, or when this is that script.
    private(set) var pinned: Script?
    /// The script's own sections, then the pinned cards, as one deck. Tracking runs over all of it.
    private(set) var parsed: ParsedScript
    /// Sections before this index are the script's own; the rest are pinned cards.
    private(set) var ownSectionCount = 1
    @ObservationIgnored private(set) var ownTokenCount = 0
    /// Progress is measured in spoken words: headings and cues take no time to read.
    @ObservationIgnored private var spokenCounts = SpokenWordCounts([])
    /// Bumped whenever the text shown must be rebuilt.
    private(set) var contentVersion = 0
    /// Why the content last changed: nil for an edit or a new script, otherwise the move between cards.
    @ObservationIgnored private(set) var lastMove: (move: Move, forward: Bool)?

    var mode: Mode { didSet { if mode != oldValue { modeChanged() } } }
    var isPlaying = false { didSet { if isPlaying != oldValue { playingChanged() } } }
    private(set) var voice: VoiceState = .off
    private(set) var isSpeaking = false
    private(set) var trackingState: TrackingState = .idle
    var isHovering = false
    /// Speed and appearance belong to the settings, so a change in Settings reaches a running prompter and the
    /// prompter's own buttons change the settings.
    var wordsPerMinute: Double {
        get { settings.wordsPerMinute }
        set { settings.wordsPerMinute = newValue }
    }
    var appearance: PrompterAppearance {
        get { settings.appearance }
        set { settings.appearance = newValue }
    }
    let settings: AppSettings

    private(set) var currentSection = 0
    private(set) var elapsed: TimeInterval = 0
    /// 0...1 through the spoken words on show: the card, or the whole scrolling script. 0 at the first spoken word, so a
    /// heading or a cue before it does not count. Updated in coarse steps so views do not redraw every frame.
    private(set) var progress: Double = 0
    /// The section "Back" returns to, offered in the status band after the speaker jumps away. Nil after a step to
    /// the next card or once they have gone back.
    private(set) var backOffer: Int?
    /// Whole seconds ahead of the target pace, negative when behind. Nil without a target, and until the prompter
    /// has played for `ReadingSchedule.leadAfter` seconds, so opening or jumping ahead never reads as being ahead.
    private(set) var lead: Int?
    /// Where the speaker should be by now at the target pace, 0...1 along the progress line. Nil when that is not in view.
    private(set) var expectedProgress: Double?

    /// Position in token units. Not observed: the prompter reads it every frame.
    @ObservationIgnored private(set) var position: Double = 0
    @ObservationIgnored private var lastTick: TimeInterval?
    @ObservationIgnored private var manualOverrideUntil: TimeInterval = 0
    @ObservationIgnored private var history: [(section: Int, position: Double)] = []
    @ObservationIgnored private var schedule: ReadingSchedule?
    /// The last place the speaker was in the script's own text, for timing while a pinned card is up.
    @ObservationIgnored private(set) var ownPosition: Double = 0
    /// Words followed and seconds spent following them, for the speaker's measured pace.
    @ObservationIgnored private var paceSample = (words: 0, seconds: 0.0, last: Int?.none)
    @ObservationIgnored private var tracker: Tracker?
    @ObservationIgnored private var pace = PaceController()
    @ObservationIgnored private var engine: SpeechEngine?
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var hintsAnchor = 0
    @ObservationIgnored private var listenStart: Double = 0
    /// Latest input level, 0...1. Not observed: the hover meter samples it on its own clock.
    @ObservationIgnored private(set) var inputLevel: Float = 0
    @ObservationIgnored var onMilestone: ((Milestone) -> Void)?
    /// A short line about something that happened around the prompter, such as its display going away. Clears itself.
    private(set) var notice: String?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    #if DEBUG
    /// Set by `ReadingSimulation`: listening starts no microphone, and speech arrives through `simulate(_:at:)`.
    @ObservationIgnored var simulatesVoice = false
    #endif

    init(script: Script, pinned: Script? = nil, settings: AppSettings) {
        self.settings = settings
        self.mode = settings.defaultMode
        self.script = script
        self.parsed = ScriptParser.parse(script.body)
        rebuildDeck(pinned: pinned)
        position = startOfBody(0)
        ownPosition = position
        publishProgress(force: true)
    }

    /// The script's sections followed by the pinned cards.
    private func rebuildDeck(pinned newPinned: Script?) {
        let own = ScriptParser.parse(script.body)
        ownSectionCount = own.sections.count
        ownTokenCount = own.tokens.count
        pinned = script.isPinnedCards ? nil : newPinned
        let pinnedCards = pinned.map { ScriptParser.parse($0.body) }
        parsed = pinnedCards.map { $0.tokens.isEmpty ? own : own.appending($0) } ?? own
        spokenCounts = SpokenWordCounts(parsed.tokens)
        schedule = script.targetDuration.map { ReadingSchedule(tokens: Array(own.tokens), target: $0) }
    }

    // MARK: Derived

    /// A pinned card is up. It shows on its own whatever the script's layout.
    var isShowingPinned: Bool { currentSection >= ownSectionCount }
    /// One card at a time: a cards script, or a pinned card brought up during a scroll script.
    var showsCards: Bool { script.layout == .cards || isShowingPinned }

    var visibleTokens: Range<Int> {
        showsCards ? parsed.sections[currentSection].tokens : 0..<ownTokenCount
    }

    /// The script's own sections, then the pinned cards.
    var cards: [Card] {
        parsed.sections.indices.map { index in
            let pinned = index >= ownSectionCount
            return Card(
                section: index,
                title: parsed.title(of: index),
                number: !pinned && index < 9 ? index + 1 : nil,
                isPinned: pinned,
                text: parsed.tokens[parsed.sections[index].body].map(\.text).joined(separator: " ")
            )
        }
    }

    struct Card: Identifiable, Equatable {
        var section: Int
        var title: String
        /// The number its shortcut uses, for the script's first nine cards.
        var number: Int?
        var isPinned: Bool
        var text: String
        var id: Int { section }
    }

    /// Neighbouring titles for the strip under the cards, within the script's cards or within the pinned ones.
    var cardStrip: (previous: String?, current: String, next: String?, count: String)? {
        guard showsCards else { return nil }
        let group = isShowingPinned ? ownSectionCount..<parsed.sections.count : 0..<ownSectionCount
        let index = currentSection - group.lowerBound
        return (
            group.contains(currentSection - 1) ? parsed.title(of: currentSection - 1) : nil,
            parsed.title(of: currentSection),
            group.contains(currentSection + 1) ? parsed.title(of: currentSection + 1) : nil,
            isShowingPinned ? "Pinned \(index + 1) of \(group.count)" : "\(index + 1) of \(group.count)"
        )
    }

    var targetDuration: TimeInterval? { script.targetDuration }

    /// Words per minute the speaker kept up while the prompter followed them, once there is enough to go on.
    var measuredPace: Double? {
        guard paceSample.seconds >= 20, paceSample.words >= 40 else { return nil }
        return Double(paceSample.words) / paceSample.seconds * 60
    }

    var isAtEnd: Bool { position >= Double(visibleTokens.upperBound) }

    var voiceProblem: SpeechEngineError? {
        if case .unavailable(let problem) = voice { problem } else { nil }
    }

    var status: Status {
        if isAtEnd && !parsed.tokens.isEmpty { return .finished }
        if !isPlaying || isHovering { return .paused }
        switch (mode, voice) {
        case (.manual, _): return .manual
        case (.fixed, _): return .fixed
        case (_, .unavailable): return .voiceOff
        case (_, .preparing): return .preparing
        case (.paced, _): return .listening
        case (.tracking, _): return trackingState == .tracking ? .tracking : (isSpeaking ? .waiting : .listening)
        }
    }

    /// A short line for the prompter's status band when voice needs the speaker's attention.
    var voiceMessage: String? {
        guard mode.usesMicrophone else { return nil }
        switch voice {
        case .unavailable(let problem): return isPlaying ? "\(problem.shortMessage) Scrolling at a fixed speed." : problem.shortMessage
        case .preparing: return "Getting ready…"
        case .off, .listening: return nil
        }
    }


    // MARK: Changes from outside

    func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func update(script newScript: Script) {
        update(script: newScript, pinned: pinned)
    }

    /// The pinned cards changed while this session runs.
    func update(pinned newPinned: Script?) {
        update(script: script, pinned: newPinned)
    }

    private func update(script newScript: Script, pinned newPinned: Script?) {
        let keepPlace = newScript.id == script.id
        let wasPinned = isShowingPinned ? currentSection - ownSectionCount : nil
        script = newScript
        rebuildDeck(pinned: newPinned)
        if let wasPinned, keepPlace, parsed.sections.indices.contains(ownSectionCount + wasPinned) {
            currentSection = ownSectionCount + wasPinned
        } else {
            currentSection = min(currentSection, ownSectionCount - 1)
        }
        if !keepPlace {
            currentSection = 0
            position = startOfBody(0)
            ownPosition = position
            elapsed = 0
            history = []
            backOffer = nil
            paceSample = (0, 0, nil)
            isPlaying = false
        }
        history.removeAll { !parsed.sections.indices.contains($0.section) }
        if let offer = backOffer, !parsed.sections.indices.contains(offer) { backOffer = nil }
        position = min(max(position, Double(visibleTokens.lowerBound)), Double(visibleTokens.upperBound))
        lastMove = nil
        contentVersion += 1
        rebuildTracker()
        publishProgress(force: true)
    }

    // MARK: Voice

    private func rebuildTracker() {
        let words = parsed.tokens.map { ScriptWord(text: $0.text, isSpoken: $0.kind == .spoken, section: $0.section) }
        tracker = Tracker(script: PreparedScript(words: words))
        reanchor()
    }

    /// Tells the tracker and the pace model that the position was set by hand.
    private func reanchor() {
        let now = CACurrentMediaTime()
        tracker?.seek(to: min(Int(position), parsed.tokens.count), at: now)
        TraceLog.write("seek pos=\(min(Int(position), parsed.tokens.count))")
        pace = PaceController(startPosition: position)
    }

    private func modeChanged() {
        if case .unavailable = voice { voice = .off }
        reanchor()
        syncListening()
    }

    private func playingChanged() {
        // Pressing play is also how a speaker retries: after they fix the microphone, voice comes back by itself.
        if isPlaying, case .unavailable = voice { voice = .off }
        syncListening()
    }

    /// The microphone is open only while a voice mode is playing.
    private func syncListening() {
        let shouldListen = isPlaying && mode.usesMicrophone
        switch (shouldListen, voice) {
        case (true, .off): startListening()
        case (false, .preparing), (false, .listening): stopListening()
        default: break
        }
    }

    private func startListening() {
        if tracker == nil { rebuildTracker() }
        voice = .preparing
        listenStart = position
        hintsAnchor = Int(position)
        TraceLog.write("listening started, mode=\(mode.rawValue), words=\(parsed.tokens.count)")
        #if DEBUG
        if simulatesVoice {
            voice = .listening
            return
        }
        #endif
        let engine = SpeechEngine()
        self.engine = engine
        let hints = tracker.map { _ in currentHints() } ?? []
        let locale = settings.speechLocale
        let microphone = settings.microphone?.uid
        listenTask = Task { [weak self] in
            do {
                let events = try await engine.start(locale: locale, microphoneUID: microphone, hints: hints)
                // Stopped while the engine was starting: make sure the microphone closes again.
                guard !Task.isCancelled else { return engine.stop() }
                self?.voice = .listening
                for await event in events {
                    guard let self, !Task.isCancelled else { break }
                    self.handle(event, at: CACurrentMediaTime())
                }
                // The engine ended without being asked to, and without saying why.
                if !Task.isCancelled, self?.voice == .listening {
                    self?.voiceStopped(because: .failed("Listening stopped."))
                }
            } catch {
                self?.voiceStopped(because: error as? SpeechEngineError ?? .failed(error.localizedDescription))
            }
        }
    }

    private func stopListening() {
        listenTask?.cancel()
        listenTask = nil
        engine?.stop()
        engine = nil
        voice = .off
        isSpeaking = false
        inputLevel = 0
        trackingState = .idle
    }

    private func currentHints() -> [String] {
        PreparedScript(words: parsed.tokens.map { ScriptWord(text: $0.text, isSpoken: $0.kind == .spoken, section: $0.section) })
            .hints(from: Int(position), span: 400, limit: 100)
    }

    private func handle(_ event: SpeechEvent, at now: TimeInterval) {
        switch event {
        case .transcript(let finalized, let volatile, let lag):
            guard mode == .tracking, var tracker else { return }
            let snapshot = tracker.ingest(TranscriptUpdate(finalized: finalized, volatile: volatile), at: now)
            self.tracker = tracker
            apply(snapshot, at: now)
            TraceLog.write("\(finalized.isEmpty ? "vol" : "FIN") lag=\(String(format: "%.2f", lag)) pos=\(snapshot.position) shown=\(String(format: "%.1f", position)) \(snapshot.state)\(snapshot.didJump ? " JUMP" : "") next=\"\(parsed.tokens.dropFirst(snapshot.position).prefix(3).map(\.text).joined(separator: " "))\" heard=\"\((finalized.isEmpty ? volatile : finalized).joined(separator: " "))\"")
        case .speaking(let speaking):
            if speaking != isSpeaking {
                isSpeaking = speaking
                TraceLog.write(speaking ? "speaking" : "silent")
            }
            if var tracker {
                let snapshot = tracker.setSpeaking(speaking, at: now)
                self.tracker = tracker
                if mode == .tracking { apply(snapshot, at: now) }
            }
        case .level(let level):
            inputLevel = level
            TraceLog.level(level)
        case .stopped(let error):
            if let error { voiceStopped(because: error) }
        }
    }

    private func apply(_ snapshot: TrackerSnapshot, at time: TimeInterval) {
        if snapshot.state != trackingState {
            trackingState = snapshot.state
            TraceLog.write("state -> \(snapshot.state) pos=\(snapshot.position)")
        }
        if snapshot.state == .tracking, Double(snapshot.position) > listenStart + 3 { onMilestone?(.followedVoice) }
        if snapshot.state == .waiting, isSpeaking { onMilestone?(.heldOffScript) }
        if snapshot.didJump { onMilestone?(.foundPlace) }
        samplePace(snapshot)
        pace.observe(snapshot, speaking: isSpeaking, at: time)
    }

    /// Counts the words read in order while the prompter follows the speaker. Jumps and time off script do not count.
    private func samplePace(_ snapshot: TrackerSnapshot) {
        guard snapshot.state == .tracking, !snapshot.didJump, let last = paceSample.last else {
            paceSample.last = snapshot.position
            return
        }
        let advance = snapshot.position - last
        if advance > 0, advance < 30 {
            paceSample.words += parsed.tokens[last..<min(snapshot.position, parsed.tokens.count)].lazy.filter { $0.kind == .spoken }.count
        }
        if advance >= 0 { paceSample.last = snapshot.position }
    }

    /// Voice following could not run. The prompter keeps going at a fixed speed and says why.
    private func voiceStopped(because problem: SpeechEngineError) {
        stopListening()
        voice = .unavailable(problem)
        TraceLog.write("voice stopped: \(problem.localizedDescription)")
        // A microphone plugged in or out mid-session: listen again on whatever is there now.
        if problem == .deviceChanged {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.voice == .unavailable(.deviceChanged) else { return }
                self.retryVoice()
            }
        }
    }

    /// Clears a voice problem and tries the microphone again.
    func retryVoice() {
        if case .unavailable = voice { voice = .off }
        syncListening()
    }

    #if DEBUG
    /// Feeds speech events as if they came from the microphone. Used by `ReadingSimulation`.
    func simulate(_ event: SpeechEvent, at time: TimeInterval) {
        guard voice == .listening else { return }
        handle(event, at: time)
    }

    func simulateVoice(_ state: VoiceState) {
        voice = state
    }

    /// For screenshots of the timer against a target.
    func simulateElapsed(_ seconds: TimeInterval) {
        elapsed = seconds
        publishProgress(force: true)
    }
    #endif

    // MARK: Transport

    func togglePlaying() {
        if isAtEnd { restart() }
        isPlaying.toggle()
    }

    /// A section opens with its first spoken line on the reading line and its heading just above.
    private func startOfBody(_ section: Int) -> Double {
        let range = parsed.sections[section]
        return Double(range.body.isEmpty ? range.tokens.lowerBound : range.body.lowerBound)
    }

    func restart() {
        position = showsCards ? startOfBody(currentSection) : startOfBody(0)
        elapsed = 0
        reanchor()
        publishProgress(force: true)
    }

    func changeSpeed(by delta: Double) {
        wordsPerMinute = min(max(wordsPerMinute + delta, 60), 320)
    }

    func userScrolled(to newPosition: Double, at time: TimeInterval) {
        position = min(max(newPosition, Double(visibleTokens.lowerBound)), Double(visibleTokens.upperBound))
        // Automatic movement waits briefly so it does not fight the user's fingers.
        manualOverrideUntil = time + 1.5
        reanchor()
        syncSectionToPosition()
        publishProgress(force: false)
    }

    func nudge(byWords words: Double, at time: TimeInterval) {
        userScrolled(to: position + words, at: time)
    }

    // MARK: Sections

    /// Straight to a section: a number key, the quick-jump field, a menu, or a pinned card. With `words`, that many of
    /// its spoken words are before the reading line.
    func jump(toSection section: Int, words: Int = 0) {
        go(to: section, move: .jump, words: words)
    }

    /// Shows a section as if the script had opened there, so there is no move for Back to undo.
    func open(atSection section: Int, words: Int = 0) {
        guard parsed.sections.indices.contains(section) else { return }
        show(section: section, position: place(words, into: section), move: .jump)
    }

    /// The section's opening place, or the start of its spoken word `words`, counted from zero.
    private func place(_ words: Int, into section: Int) -> Double {
        words > 0 ? Double(parsed.token(atWord: words, inSection: section)) : startOfBody(section)
    }

    func nextSection() { step(by: 1) }
    func previousSection() { step(by: -1) }

    /// Next and previous stay within the script's cards, or within the pinned cards while one is up.
    private func step(by offset: Int) {
        let group = isShowingPinned ? ownSectionCount..<parsed.sections.count : 0..<ownSectionCount
        guard group.contains(currentSection + offset) else { return }
        go(to: currentSection + offset, move: .step)
    }

    var canGoBack: Bool { !history.isEmpty }

    /// Returns to where the speaker was before the last move.
    func goBack() {
        guard let previous = history.popLast() else { return }
        show(section: previous.section, position: previous.position, move: .back)
        backOffer = nil
    }

    private func go(to section: Int, move: Move, words: Int = 0) {
        guard parsed.sections.indices.contains(section) else { return }
        history.append((currentSection, position))
        if history.count > 20 { history.removeFirst() }
        // Back is offered after a jump away, not after reading on into the next card or starting this one again.
        let away = section != currentSection && (move == .jump || (move == .voice && section != currentSection + 1 && !isShowingPinned))
        backOffer = away ? currentSection : nil
        show(section: section, position: place(words, into: section), move: move)
    }

    private func show(section: Int, position newPosition: Double, move: Move) {
        let before = display(for: currentSection)
        let forward = section > currentSection
        currentSection = section
        position = newPosition
        if !isShowingPinned { ownPosition = position }
        if display(for: section) != before {
            lastMove = (move, forward)
            contentVersion += 1
        }
        if move != .voice { reanchor() }
        publishProgress(force: true)
    }

    private enum Display: Equatable {
        case scroll
        case card(Int)
    }

    /// What a section is shown in: the whole script when it scrolls, or a card of its own.
    private func display(for section: Int) -> Display {
        script.layout == .scroll && section < ownSectionCount ? .scroll : .card(section)
    }

    // MARK: Time

    func tick(at time: TimeInterval) {
        defer { lastTick = time }
        guard let lastTick else { return }
        let delta = min(time - lastTick, 0.1)
        guard isPlaying, !isHovering, !isAtEnd else { return }
        elapsed += delta
        if mode == .tracking, voice == .listening, trackingState == .tracking { paceSample.seconds += delta }
        guard time >= manualOverrideUntil else {
            publishProgress(force: false)
            return
        }

        let end = Double(visibleTokens.upperBound)
        switch mode {
        case .tracking where voiceProblem == nil:
            if var tracker {
                let snapshot = tracker.tick(at: time)
                self.tracker = tracker
                apply(snapshot, at: time)
            }
            followVoice(to: pace.position(at: time))
        case .paced where voiceProblem == nil:
            pace.advanceWithoutTracking(speaking: isSpeaking, at: time)
            followVoice(to: pace.position(at: time))
        case .tracking, .paced, .fixed:
            position = min(position + wordsPerMinute / 60 * delta, end)
        case .manual:
            break
        }
        syncSectionToPosition()
        publishProgress(force: false)
    }

    private func followVoice(to target: Double) {
        let total = Double(parsed.tokens.count)
        let clamped = min(max(target, 0), total)
        // Speech that lands in another card brings that card up, and Back returns from it.
        if !parsed.tokens.isEmpty {
            let token = min(Int(clamped), parsed.tokens.count - 1)
            let section = parsed.tokens[token].section
            if display(for: section) != display(for: currentSection), parsed.sections.indices.contains(section) {
                go(to: section, move: .voice)
            }
        }
        position = clamped
        if !isShowingPinned { ownPosition = position }
        if abs(Int(position) - hintsAnchor) > 200 {
            hintsAnchor = Int(position)
            let hints = currentHints()
            Task { [engine] in await engine?.updateHints(hints) }
        }
    }

    private func syncSectionToPosition() {
        if !isShowingPinned { ownPosition = position }
        guard !showsCards else { return }
        let token = min(Int(position), max(ownTokenCount - 1, 0))
        if let section = parsed.sections.prefix(ownSectionCount).firstIndex(where: { $0.tokens.contains(token) }), section != currentSection {
            currentSection = section
        }
    }

    private func publishProgress(force: Bool) {
        let range = visibleTokens
        let value = spokenCounts.fraction(at: position, within: range)
        if force || abs(value - progress) > 0.004 { progress = value }

        guard let schedule else {
            if lead != nil { lead = nil }
            if expectedProgress != nil { expectedProgress = nil }
            return
        }
        let newLead = schedule.lead(position: ownPosition, elapsed: elapsed).map { Int($0.rounded()) }
        if newLead != lead { lead = newLead }
        let expected = Double(schedule.expectedPosition(elapsed: elapsed))
        let fraction = (range.lowerBound...range.upperBound).contains(Int(expected)) ? spokenCounts.fraction(at: expected, within: range) : nil
        let changed = switch (fraction, expectedProgress) {
        case (nil, nil): false
        case let (new?, old?): abs(new - old) > 0.004
        default: true
        }
        if changed || force { expectedProgress = fraction }
    }
}
