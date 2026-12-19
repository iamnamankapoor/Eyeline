@preconcurrency import AVFoundation
import Speech
import SwiftUI

struct VoiceSettings: View {
    @Bindable var model: AppModel
    @State private var monitor = MicrophoneMonitor()
    @State private var languages: [Locale] = []

    private var settings: AppSettings { model.settings }

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Microphone", selection: Binding(get: { settings.microphone?.uid }, set: choose)) {
                    Text(monitor.systemDefault.map { "System default (\($0.name))" } ?? "System default").tag(String?.none)
                    if !monitor.inputs.isEmpty { Divider() }
                    ForEach(monitor.inputs) { input in
                        Text(input.name).tag(Optional(input.uid))
                    }
                    if let missing = missingMicrophone {
                        Text("\(missing.name) (not connected)").tag(Optional(missing.uid))
                    }
                }
                if let missing = missingMicrophone {
                    InlineNote("\(missing.name) is not connected, so Eyeline is using the system default. It switches back when you reconnect it.")
                }

                LabeledContent("Input level") {
                    InputLevelMeter(level: monitor.level, isActive: monitor.access == .authorized)
                }
            } footer: {
                Text("Speak and the meter should move. If it stays still, choose another microphone.")
                    .settingsFooter()
            }

            Section {
                LabeledContent("Microphone access") {
                    accessControl
                }
            } footer: {
                Text("What Eyeline hears is recognized on this Mac. Audio is never saved or sent anywhere.")
                    .settingsFooter()
            }

            Section {
                Picker("Language", selection: $settings.languageIdentifier) {
                    Text("Same as system (\(Self.name(of: Locale.current)))").tag(String?.none)
                    if !languages.isEmpty { Divider() }
                    ForEach(languages, id: \.identifier) { locale in
                        Text(Self.name(of: locale)).tag(Optional(locale.identifier(.bcp47)))
                    }
                }
                .disabled(languages.isEmpty)
            } footer: {
                if settings.speechLocale.language.languageCode != .english {
                    Text("Follow my words is tuned for English. In other languages, Scroll while I speak may keep up better.")
                        .settingsFooter()
                }
            }
        }
        .settingsPane()
        .onAppear { monitor.start(microphoneUID: settings.microphone?.uid) }
        .onDisappear { monitor.stop() }
        .onChange(of: settings.microphone) { monitor.start(microphoneUID: settings.microphone?.uid) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            monitor.start(microphoneUID: settings.microphone?.uid)
        }
        .task {
            languages = await SpeechTranscriber.supportedLocales.sorted { Self.name(of: $0) < Self.name(of: $1) }
        }
    }

    private var missingMicrophone: MicrophoneChoice? {
        guard let chosen = settings.microphone, !monitor.inputs.contains(where: { $0.uid == chosen.uid }) else { return nil }
        return chosen
    }

    private func choose(_ uid: String?) {
        if let uid, let input = monitor.inputs.first(where: { $0.uid == uid }) {
            settings.microphone = MicrophoneChoice(uid: input.uid, name: input.name)
        } else if uid == nil {
            settings.microphone = nil
        }
    }

    @ViewBuilder private var accessControl: some View {
        switch monitor.access {
        case .authorized:
            Text("Allowed").foregroundStyle(.secondary)
        case .notDetermined:
            HStack {
                Text("Not asked yet").foregroundStyle(.secondary)
                Button("Allow…") { Task { await monitor.requestAccess(microphoneUID: settings.microphone?.uid) } }
            }
        default:
            HStack {
                Text("Turned off").foregroundStyle(.secondary)
                Button("Open Privacy Settings") { SystemSettings.open(.microphone) }
            }
        }
    }

    private static func name(of locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }
}

/// A row of small bars like the input meter in System Settings. Lit bars use the accent colour.
struct InputLevelMeter: View {
    let level: Float
    let isActive: Bool
    private let bars = 16

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<bars, id: \.self) { index in
                Capsule()
                    .fill(Float(index) < level * Float(bars) ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 5, height: 11)
            }
        }
        .opacity(isActive ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue(isActive ? "\(Int(level * 100)) percent" : "Off until microphone access is allowed")
    }
}

/// Lists microphones and meters the chosen one while the Voice settings are on screen.
@Observable
final class MicrophoneMonitor {
    private(set) var inputs: [AudioInput] = []
    private(set) var systemDefault: AudioInput?
    private(set) var level: Float = 0
    private(set) var access = AVCaptureDevice.authorizationStatus(for: .audio)

    @ObservationIgnored private var meter: LevelMeter?
    @ObservationIgnored private var deviceObserver: AnyObject?
    @ObservationIgnored private var microphoneUID: String?

    func start(microphoneUID: String?) {
        self.microphoneUID = microphoneUID
        refreshDevices()
        if deviceObserver == nil {
            deviceObserver = AudioInputs.observe { [weak self] in
                guard let self else { return }
                refreshDevices()
                restartMeter()
            }
        }
        access = AVCaptureDevice.authorizationStatus(for: .audio)
        restartMeter()
    }

    func stop() {
        meter?.stop()
        meter = nil
        deviceObserver = nil
        level = 0
    }

    func requestAccess(microphoneUID: String?) async {
        _ = await SpeechEngine.requestMicrophone()
        start(microphoneUID: microphoneUID)
    }

    private func refreshDevices() {
        inputs = AudioInputs.all()
        systemDefault = AudioInputs.systemDefault()
    }

    private func restartMeter() {
        meter?.stop()
        meter = nil
        level = 0
        // Never ask for the microphone from here; the first prompter session asks, with an explanation.
        guard access == .authorized else { return }
        let meter = LevelMeter()
        meter.start(microphoneUID: microphoneUID) { [weak self] level in
            self?.level = level
        }
        self.meter = meter
    }
}

/// Measures input level on its own audio engine. Runs only while a meter is visible.
nonisolated final class LevelMeter: @unchecked Sendable {
    private let audio = AVAudioEngine()
    private let lock = NSLock()
    private var peak: Float = 0
    private var lastSent: TimeInterval = 0

    func start(microphoneUID: String?, onLevel: @escaping @MainActor (Float) -> Void) {
        let input = audio.inputNode
        if let microphoneUID, let unit = input.audioUnit { AudioInputs.select(uid: microphoneUID, on: unit) }
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for index in 0..<Int(buffer.frameLength) { sum += channel[index] * channel[index] }
            let level = min((sum / Float(buffer.frameLength)).squareRoot() * 6, 1)
            let now = CACurrentMediaTime()
            // About 15 updates a second is enough for a meter and keeps SwiftUI quiet.
            let send: Float? = lock.withLock {
                peak = max(peak, level)
                guard now - lastSent > 1.0 / 15 else { return nil }
                defer { peak = 0; lastSent = now }
                return peak
            }
            if let send { Task { @MainActor in onLevel(send) } }
        }
        audio.prepare()
        try? audio.start()
    }

    func stop() {
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
    }
}

/// Panes of System Settings that Eyeline points people to.
enum SystemSettings {
    enum Pane: String {
        case microphone = "Privacy_Microphone"
        case screenRecording = "Privacy_ScreenCapture"
    }

    static func open(_ pane: Pane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }
}
