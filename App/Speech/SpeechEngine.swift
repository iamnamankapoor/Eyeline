@preconcurrency import AVFoundation
import Speech

/// What the microphone and recogniser report while a session is listening.
nonisolated enum SpeechEvent: Sendable {
    /// `finalized` are words that will not change. `volatile` is the current guess for what follows and replaces the previous guess.
    /// `lag` is how far the recognised audio trails the audio captured so far, in seconds.
    case transcript(finalized: [String], volatile: [String], lag: Double)
    /// Whether the speaker is talking, by level. Arrives without waiting for recognition.
    case speaking(Bool)
    /// Input level, 0...1, for meters.
    case level(Float)
    case stopped(SpeechEngineError?)
}

nonisolated enum SpeechEngineError: Error, LocalizedError, Equatable, Sendable {
    case microphoneDenied
    case languageUnsupported(String)
    case noInput
    /// A device was plugged in or removed mid-session. Listening can simply start again.
    case deviceChanged
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Microphone access is off for Eyeline. Turn it on in System Settings, Privacy & Security, Microphone."
        case .languageUnsupported(let language): "On-device speech recognition is not available for \(language). Choose another language in Settings, Voice."
        case .noInput: "No microphone was found."
        case .deviceChanged: "The microphone changed. Eyeline will listen again in a moment."
        case .failed(let reason): reason
        }
    }

    /// Fits in the prompter's status band.
    var shortMessage: String {
        switch self {
        case .microphoneDenied: "Microphone is off."
        case .languageUnsupported: "Language not supported."
        case .noInput: "No microphone found."
        case .deviceChanged: "Microphone changed."
        case .failed: "Voice stopped."
        }
    }

    /// Whether trying again could help without the user changing anything first.
    var isRetryable: Bool {
        switch self {
        case .microphoneDenied, .languageUnsupported: false
        case .noInput, .deviceChanged, .failed: true
        }
    }
}

/// Captures the microphone and runs Apple's on-device recogniser with volatile results.
///
/// Voice processing is left off on purpose: turning it on can cut the input of a meeting app sharing the microphone.
nonisolated final class SpeechEngine: @unchecked Sendable {
    private let audio = AVAudioEngine()
    private let lock = NSLock()
    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var eventContinuation: AsyncStream<SpeechEvent>.Continuation?
    private var configurationObserver: NSObjectProtocol?
    private var gate = SpeakingGate()
    private var capturedSeconds: Double = 0

    static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    /// Starts listening on the microphone with `microphoneUID`, or the system default when it is nil or not connected.
    /// The stream ends with `.stopped` when listening ends for any reason.
    func start(locale: Locale, microphoneUID: String?, hints: [String]) async throws -> AsyncStream<SpeechEvent> {
        guard await Self.requestMicrophone() else { throw SpeechEngineError.microphoneDenied }
        guard SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw SpeechEngineError.languageUnsupported(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
        }

        // SpeechTranscriber, not DictationTranscriber. Dictation reports words sooner (median 0.43 s against 0.70 s,
        // Tools/latency, 2026-12-15) but in a live reading it misheard far more, never finalised, and its guess grew
        // without limit until tracking stalled. Accuracy matters more here; the pace model covers the extra delay.
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if await AssetInventory.status(forModules: [transcriber]) != .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        let input = audio.inputNode
        if let microphoneUID, let unit = input.audioUnit {
            AudioInputs.select(uid: microphoneUID, on: unit)
        }
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else { throw SpeechEngineError.noInput }
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: inputFormat),
              let converter = AVAudioConverter(from: inputFormat, to: analyzerFormat) else {
            throw SpeechEngineError.failed("The microphone's audio format is not supported.")
        }

        let (inputs, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let (events, eventContinuation) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))

        let context = AnalysisContext()
        context.contextualStrings[.general] = hints
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.setContext(context)

        lock.withLock {
            self.analyzer = analyzer
            self.inputContinuation = inputContinuation
            self.eventContinuation = eventContinuation
            self.gate = SpeakingGate()
            self.capturedSeconds = 0
        }

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.process(buffer, converter: converter, outputFormat: analyzerFormat)
        }
        audio.prepare()
        try audio.start()
        try await analyzer.start(inputSequence: inputs)

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let words = String(result.text.characters).split(whereSeparator: \.isWhitespace).map(String.init)
                    let captured = self?.lock.withLock { self?.capturedSeconds ?? 0 } ?? 0
                    let lag = captured - result.range.end.seconds
                    eventContinuation.yield(result.isFinal ? .transcript(finalized: words, volatile: [], lag: lag) : .transcript(finalized: [], volatile: words, lag: lag))
                }
                self?.finish(with: nil)
            } catch is CancellationError {
                self?.finish(with: nil)
            } catch {
                self?.finish(with: .failed(error.localizedDescription))
            }
        }

        // A device being plugged in or removed invalidates the tap's format. Ending the stream lets the session restart cleanly.
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio, queue: nil) { [weak self] _ in
            self?.finish(with: .deviceChanged)
        }
        return events
    }

    func updateHints(_ hints: [String]) async {
        guard let analyzer = lock.withLock({ self.analyzer }) else { return }
        let context = AnalysisContext()
        context.contextualStrings[.general] = hints
        try? await analyzer.setContext(context)
    }

    func stop() {
        finish(with: nil)
    }

    private func finish(with error: SpeechEngineError?) {
        let (analyzer, inputs, events) = lock.withLock {
            let captured = (self.analyzer, self.inputContinuation, self.eventContinuation)
            self.analyzer = nil
            self.inputContinuation = nil
            self.eventContinuation = nil
            return captured
        }
        guard events != nil else { return }
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
        inputs?.finish()
        resultsTask?.cancel()
        resultsTask = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        events?.yield(.stopped(error))
        events?.finish()
    }

    /// Runs on the audio thread.
    private func process(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, outputFormat: AVAudioFormat) {
        let (inputs, events) = lock.withLock { (inputContinuation, eventContinuation) }
        guard let inputs, let events else { return }

        let level = Self.rms(of: buffer)
        events.yield(.level(min(level * 6, 1)))
        let time = CACurrentMediaTime()
        if let change = lock.withLock({ gate.update(level: level, at: time) }) {
            events.yield(.speaking(change))
        }

        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, converted.frameLength > 0 else { return }
        inputs.yield(AnalyzerInput(buffer: converted))
        lock.withLock { capturedSeconds += Double(buffer.frameLength) / buffer.format.sampleRate }
    }

    private static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) {
            sum += channel[index] * channel[index]
        }
        return (sum / Float(buffer.frameLength)).squareRoot()
    }
}

/// Decides "speaking" from level alone, relative to a noise floor it learns as it goes.
nonisolated struct SpeakingGate: Sendable {
    private var noiseFloor: Float = 0.004
    private var speaking = false
    private var lastLoud: TimeInterval = 0
    private var lastUpdate: TimeInterval?

    /// Speech must be this many times louder than the room. Lower picks up keyboard noise; higher misses quiet talkers.
    private let ratio: Float = 3.0
    /// Speech keeps counting as speech through gaps this long, which covers pauses between words and breaths.
    private let hangover: TimeInterval = 0.8
    /// The floor drops to a quieter room within a fraction of a second.
    private let fallPerSecond: Float = 4
    /// The floor rises slowly, 5% of the gap per second, so quiet speech is not learned as room noise.
    /// A faster rise was the cause of speech being reported as silence in a live reading on 2026-12-15.
    private let risePerSecond: Float = 0.05

    /// Returns the new state when it changes.
    mutating func update(level: Float, at time: TimeInterval) -> Bool? {
        let elapsed = Float(min(time - (lastUpdate ?? time), 0.5))
        lastUpdate = time
        let threshold = max(noiseFloor * ratio, 0.006)
        let loud = level > threshold
        if loud {
            lastLoud = time
        } else {
            let rate = level < noiseFloor ? fallPerSecond : risePerSecond
            noiseFloor += (level - noiseFloor) * min(rate * elapsed, 1)
        }
        let now = loud || (speaking && time - lastLoud < hangover)
        guard now != speaking else { return nil }
        speaking = now
        return now
    }
}
