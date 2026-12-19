import AppKit
import Observation

/// Every preference Eyeline keeps. The one place settings are read and written; views and the running
/// prompter read from here, so a change shows up everywhere at once.
@Observable
final class AppSettings {
    /// How a new prompter session starts moving. Changing the mode inside a session does not change this.
    var defaultMode: PrompterSession.Mode { didSet { defaults.set(defaultMode.rawValue, forKey: Key.mode) } }
    /// Speed for fixed scrolling. The prompter's own speed buttons change this too.
    var wordsPerMinute: Double { didSet { defaults.set(wordsPerMinute, forKey: Key.wordsPerMinute) } }
    var appearance: PrompterAppearance { didSet { store(appearance) } }
    /// Whether a light under the prompter brightens while the speaker talks.
    var voiceGlowEnabled: Bool { didSet { defaults.set(voiceGlowEnabled, forKey: Key.voiceGlowEnabled) } }
    var voiceGlow: VoiceGlowStyle { didSet { defaults.set(voiceGlow.rawValue, forKey: Key.voiceGlow) } }
    /// Size of the prompter's text area, set by dragging its edges. Nil until the user resizes it.
    var prompterSize: CGSize? {
        didSet {
            defaults.set(prompterSize.map { Double($0.width) }, forKey: Key.width)
            defaults.set(prompterSize.map { Double($0.height) }, forKey: Key.height)
        }
    }
    /// The chosen input device. Nil means the system default.
    var microphone: MicrophoneChoice? {
        didSet {
            defaults.set(microphone?.uid, forKey: Key.microphoneUID)
            defaults.set(microphone?.name, forKey: Key.microphoneName)
        }
    }
    /// Speech recognition language. Nil follows the system language.
    var languageIdentifier: String? { didSet { defaults.set(languageIdentifier, forKey: Key.language) } }
    /// Whether the prompter is left out of screen sharing and screenshots.
    var hidesFromCapture: Bool { didSet { defaults.set(hidesFromCapture, forKey: Key.hidesFromCapture) } }
    /// Whether the library and settings windows are left out too. Off by default: macOS animates minimizing and
    /// full screen from a picture of the window, so a hidden window jumps instead of gliding.
    var hidesLibraryFromCapture: Bool { didSet { defaults.set(hidesLibraryFromCapture, forKey: Key.hidesLibraryFromCapture) } }
    var shortcuts: [ShortcutAction: KeyCombo] { didSet { store(shortcuts) } }
    /// Set once the introduction has been finished or dismissed. It never comes back by itself after that.
    var introductionFinished: Bool { didSet { defaults.set(introductionFinished, forKey: Key.introductionFinished) } }
    /// The speaker's pace from sessions where the prompter followed their voice. Nil until there is one.
    var measuredWordsPerMinute: Double? { didSet { defaults.set(measuredWordsPerMinute, forKey: Key.measuredPace) } }
    /// When each script last ran in the prompter, by script id.
    var lastUsed: [UUID: Date] {
        didSet { defaults.set(Dictionary(uniqueKeysWithValues: lastUsed.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) }), forKey: Key.lastUsed) }
    }
    /// Whether the editor shows the script in a prompter as you write.
    var showsEditorPreview: Bool { didSet { defaults.set(showsEditorPreview, forKey: Key.editorPreview) } }
    /// The format chosen the last time a script was exported, as a type identifier.
    var exportFormat: String? { didSet { defaults.set(exportFormat, forKey: Key.exportFormat) } }
    /// Whether AI tools on this Mac can reach Eyeline's MCP server. Off until the user turns it on.
    var connectAIEnabled: Bool { didSet { defaults.set(connectAIEnabled, forKey: Key.mcpEnabled) } }
    /// The MCP server's port on 127.0.0.1, kept so a tool's configuration keeps working.
    var mcpPort: Int? { didSet { defaults.set(mcpPort, forKey: Key.mcpPort) } }
    /// The bearer token every request to the MCP server must carry. Made when the server is first turned on.
    var mcpToken: String? { didSet { defaults.set(mcpToken, forKey: Key.mcpToken) } }
    /// Whether a phone on the local network can drive the prompter.
    var remoteEnabled: Bool { didSet { defaults.set(remoteEnabled, forKey: Key.remoteEnabled) } }
    /// The phone remote's port, kept so the page on the phone reconnects after Eyeline restarts.
    var remotePort: Int? { didSet { defaults.set(remotePort, forKey: Key.remotePort) } }
    /// The paired phone's session token. Nil when no phone is paired.
    var remoteSession: String? { didSet { defaults.set(remoteSession, forKey: Key.remoteSession) } }
    /// The display chosen for the prompter, by set of connected displays. A set with no entry uses the automatic choice.
    var prompterDisplays: [String: String] { didSet { defaults.set(prompterDisplays, forKey: Key.prompterDisplays) } }
    /// The scripts folder the user chose, as a security-scoped bookmark. Nil means Eyeline's own folder.
    var scriptsFolderBookmark: Data? { didSet { defaults.set(scriptsFolderBookmark, forKey: Key.scriptsFolder) } }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaultMode = defaults.string(forKey: Key.mode).flatMap(PrompterSession.Mode.init) ?? .tracking
        let speed = defaults.double(forKey: Key.wordsPerMinute)
        wordsPerMinute = speed > 0 ? speed : 150

        var appearance = PrompterAppearance()
        let size = defaults.double(forKey: Key.fontSize)
        if size > 0 { appearance.fontSize = min(max(size, PrompterAppearance.fontSizes.lowerBound), PrompterAppearance.fontSizes.upperBound) }
        appearance.fontDesign = defaults.string(forKey: Key.fontDesign).flatMap(PrompterFontDesign.init) ?? .system
        appearance.lineSpacing = defaults.string(forKey: Key.lineSpacing).flatMap(PrompterLineSpacing.init) ?? .standard
        appearance.letterSpacing = defaults.string(forKey: Key.letterSpacing).flatMap(PrompterLetterSpacing.init) ?? .normal
        appearance.textColor = defaults.string(forKey: Key.textColor).flatMap(PrompterTextColor.init) ?? .warmWhite
        self.appearance = appearance
        voiceGlowEnabled = defaults.object(forKey: Key.voiceGlowEnabled) as? Bool ?? true
        voiceGlow = defaults.string(forKey: Key.voiceGlow).flatMap(VoiceGlowStyle.init) ?? .ember

        let width = defaults.double(forKey: Key.width)
        let height = defaults.double(forKey: Key.height)
        prompterSize = width > 0 && height > 0 ? CGSize(width: width, height: height) : nil

        if let uid = defaults.string(forKey: Key.microphoneUID) {
            microphone = MicrophoneChoice(uid: uid, name: defaults.string(forKey: Key.microphoneName) ?? uid)
        } else {
            microphone = nil
        }
        languageIdentifier = defaults.string(forKey: Key.language)
        hidesFromCapture = defaults.object(forKey: Key.hidesFromCapture) as? Bool ?? true
        hidesLibraryFromCapture = defaults.bool(forKey: Key.hidesLibraryFromCapture)
        shortcuts = Self.loadShortcuts(from: defaults)
        introductionFinished = defaults.bool(forKey: Key.introductionFinished)
        let pace = defaults.double(forKey: Key.measuredPace)
        measuredWordsPerMinute = pace > 0 ? pace : nil
        let used = defaults.dictionary(forKey: Key.lastUsed) as? [String: Double] ?? [:]
        lastUsed = Dictionary(uniqueKeysWithValues: used.compactMap { key, value in UUID(uuidString: key).map { ($0, Date(timeIntervalSince1970: value)) } })
        showsEditorPreview = defaults.bool(forKey: Key.editorPreview)
        exportFormat = defaults.string(forKey: Key.exportFormat)
        connectAIEnabled = defaults.bool(forKey: Key.mcpEnabled)
        mcpPort = defaults.object(forKey: Key.mcpPort) as? Int
        mcpToken = defaults.string(forKey: Key.mcpToken)
        remoteEnabled = defaults.bool(forKey: Key.remoteEnabled)
        remotePort = defaults.object(forKey: Key.remotePort) as? Int
        remoteSession = defaults.string(forKey: Key.remoteSession)
        prompterDisplays = defaults.dictionary(forKey: Key.prompterDisplays) as? [String: String] ?? [:]
        scriptsFolderBookmark = defaults.data(forKey: Key.scriptsFolder)
    }

    // MARK: Derived

    /// Development screenshots set EYELINE_CAPTURE_VISIBLE so capture can see Eyeline whatever the setting says.
    static let captureVisibleOverride = ProcessInfo.processInfo.environment["EYELINE_CAPTURE_VISIBLE"] != nil

    var windowSharingType: NSWindow.SharingType {
        hidesFromCapture && !Self.captureVisibleOverride ? .none : .readOnly
    }

    /// How the library and settings windows are shared. Separate from the prompter's, so they can animate normally.
    var libraryWindowSharingType: NSWindow.SharingType {
        hidesLibraryFromCapture && !Self.captureVisibleOverride ? .none : .readOnly
    }

    var speechLocale: Locale { languageIdentifier.map(Locale.init(identifier:)) ?? Locale.current }

    func shortcut(for action: ShortcutAction) -> KeyCombo { shortcuts[action] ?? action.defaultCombo }

    /// Words per minute for estimates of speaking time: the fixed speed when that is how the prompter moves,
    /// otherwise the speaker's measured pace, or 150 until there is one.
    var speakingRate: Double {
        defaultMode == .fixed ? wordsPerMinute : measuredWordsPerMinute ?? 150
    }

    /// Folds a session's pace into the measured pace, so one fast or slow session moves it only part of the way.
    func recordPace(_ wordsPerMinute: Double) {
        let pace = min(max(wordsPerMinute, 80), 240)
        measuredWordsPerMinute = measuredWordsPerMinute.map { ($0 * 0.6 + pace * 0.4).rounded() } ?? pace.rounded()
    }

    // MARK: Storage

    private enum Key {
        // The first five keys predate this store; keeping them keeps existing preferences.
        static let wordsPerMinute = "wordsPerMinute"
        static let fontSize = "prompter.fontSize"
        static let mode = "prompter.mode"
        static let width = "prompter.width"
        static let height = "prompter.height"
        static let fontDesign = "prompter.fontDesign"
        static let lineSpacing = "prompter.lineSpacing"
        static let letterSpacing = "prompter.letterSpacing"
        static let textColor = "prompter.textColor"
        static let voiceGlow = "prompter.voiceGlow"
        static let voiceGlowEnabled = "prompter.voiceGlowEnabled"
        static let microphoneUID = "voice.microphoneUID"
        static let microphoneName = "voice.microphoneName"
        static let language = "voice.language"
        static let hidesFromCapture = "privacy.hidesFromCapture"
        static let hidesLibraryFromCapture = "privacy.hidesLibraryFromCapture"
        static let shortcuts = "shortcuts"
        static let introductionFinished = "introduction.finished"
        static let measuredPace = "voice.measuredWordsPerMinute"
        static let lastUsed = "library.lastUsed"
        static let editorPreview = "editor.showsPreview"
        static let exportFormat = "library.exportFormat"
        static let scriptsFolder = "library.scriptsFolderBookmark"
        static let mcpEnabled = "connect.mcp.enabled"
        static let mcpPort = "connect.mcp.port"
        static let mcpToken = "connect.mcp.token"
        static let remoteEnabled = "connect.remote.enabled"
        static let remotePort = "connect.remote.port"
        static let remoteSession = "connect.remote.session"
        static let prompterDisplays = "prompter.displays"
    }

    private func store(_ appearance: PrompterAppearance) {
        defaults.set(Double(appearance.fontSize), forKey: Key.fontSize)
        defaults.set(appearance.fontDesign.rawValue, forKey: Key.fontDesign)
        defaults.set(appearance.lineSpacing.rawValue, forKey: Key.lineSpacing)
        defaults.set(appearance.letterSpacing.rawValue, forKey: Key.letterSpacing)
        defaults.set(appearance.textColor.rawValue, forKey: Key.textColor)
    }

    /// Only bindings that differ from the defaults are stored, so a changed default reaches everyone who kept it.
    private func store(_ shortcuts: [ShortcutAction: KeyCombo]) {
        let changed = shortcuts.filter { $0.value != $0.key.defaultCombo }
        let plist = Dictionary(uniqueKeysWithValues: changed.map { ($0.key.rawValue, $0.value.plist) })
        defaults.set(plist.isEmpty ? nil : plist, forKey: Key.shortcuts)
    }

    private static func loadShortcuts(from defaults: UserDefaults) -> [ShortcutAction: KeyCombo] {
        let stored = defaults.dictionary(forKey: Key.shortcuts) ?? [:]
        var result: [ShortcutAction: KeyCombo] = [:]
        for action in ShortcutAction.allCases {
            result[action] = (stored[action.rawValue] as? [String: Int]).flatMap(KeyCombo.init(plist:)) ?? action.defaultCombo
        }
        return result
    }
}

struct MicrophoneChoice: Equatable, Hashable {
    /// Core Audio's device UID, which stays the same across reconnections.
    var uid: String
    /// Kept so the settings can name a device that is not connected right now.
    var name: String
}
