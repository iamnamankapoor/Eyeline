import ScriptKit
import ServiceManagement
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, voice, shortcuts, connect, privacy
    var id: String { rawValue }
}

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                GeneralSettings(model: model)
            }
            Tab("Appearance", systemImage: "textformat", value: SettingsTab.appearance) {
                AppearanceSettings(settings: model.settings)
            }
            Tab("Voice", systemImage: "waveform", value: SettingsTab.voice) {
                VoiceSettings(model: model)
            }
            Tab("Shortcuts", systemImage: "command", value: SettingsTab.shortcuts) {
                ShortcutSettings(model: model)
            }
            Tab("Connect", systemImage: "link", value: SettingsTab.connect) {
                ConnectSettings(model: model)
            }
            Tab("Privacy", systemImage: "hand.raised", value: SettingsTab.privacy) {
                PrivacySettings(model: model)
            }
        }
        .frame(width: 580)
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Bindable var model: AppModel
    @State private var loginItem = LoginItem()
    /// Bumped when displays are connected or removed, so the display list redraws.
    @State private var displays = 0

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                LabeledContent("Scripts folder") {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(model.scriptsFolder.path(percentEncoded: false).abbreviatingHome)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .help(model.scriptsFolder.path(percentEncoded: false))
                        HStack(spacing: 8) {
                            Button("Show in Finder") { NSWorkspace.shared.open(model.scriptsFolder) }
                            Button("Change…") { model.chooseScriptsFolder() }
                        }
                    }
                }
                if let problem = model.folderProblem {
                    InlineNote(problem) {
                        HStack {
                            Button("Try Again") { model.retryChosenFolder() }
                            Button("Choose Another Folder…") { model.chooseScriptsFolder() }
                            Button("Keep Using Eyeline's Folder") { model.useDefaultFolder() }
                        }
                    }
                } else if model.usesChosenFolder {
                    LabeledContent {
                        Button("Use Eyeline's Folder") { model.useDefaultFolder() }
                    } label: {
                        Text("Eyeline's own folder")
                        Text("Go back to the folder Eyeline keeps for you. You can bring your scripts along.")
                    }
                }
            } footer: {
                Text("Each script is a plain text file in this folder. Changes you make to them in other apps show up here.")
                    .settingsFooter()
            }

            Section {
                let options = PrompterDisplay.options
                Picker(selection: Binding(
                    get: { _ = displays; return PrompterDisplay.choice(in: settings) ?? "" },
                    set: { PrompterDisplay.setChoice($0.isEmpty ? nil : $0, in: settings) }
                )) {
                    Text("Automatic").tag("")
                    ForEach(options) { option in Text(option.name).tag(option.id) }
                } label: {
                    Text("Show the prompter on")
                    Text("Automatic is \(PrompterDisplay.automaticDescription.prefix(1).lowercased() + PrompterDisplay.automaticDescription.dropFirst()). Eyeline remembers your choice for each set of displays you connect.")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in displays += 1 }

            Section("When the prompter starts") {
                Picker("Way the prompter moves", selection: $settings.defaultMode) {
                    ForEach(PrompterSession.Mode.allCases) { mode in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.label)
                            Text(mode.explanation)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                .accessibilityLabel("Way the prompter moves")

                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: $settings.wordsPerMinute.rounded(to: 10), in: 60...320)
                            .accessibilityLabel("Speed")
                            .accessibilityValue("\(Int(settings.wordsPerMinute)) words per minute")
                        Text("\(Int(settings.wordsPerMinute)) wpm")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                } label: {
                    Text("Speed")
                    Text("For fixed speed, and whenever voice is not available.")
                }
            }

            Section {
                Toggle("Open Eyeline when you log in", isOn: Binding(get: { loginItem.isOn }, set: { loginItem.set($0) }))
                if let problem = loginItem.problem {
                    InlineNote(problem.message) {
                        Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
            }
        }
        .settingsPane()
        .onAppear { loginItem.refresh() }
    }
}

/// Launch at login through SMAppService, which reports its own state; nothing is stored in Eyeline's settings.
@Observable
private final class LoginItem {
    enum Problem: Equatable {
        case needsApproval
        case failed(String)

        var message: String {
            switch self {
            case .needsApproval: "macOS needs your approval. Turn Eyeline on in System Settings, General, Login Items."
            case .failed(let reason): "Eyeline could not change this. \(reason)"
            }
        }
    }

    private(set) var isOn = false
    private(set) var problem: Problem?

    func refresh() {
        let status = SMAppService.mainApp.status
        isOn = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            problem = .needsApproval
        } else if problem == .needsApproval {
            problem = nil
        }
    }

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            problem = nil
        } catch {
            problem = .failed(error.localizedDescription)
        }
        refresh()
    }
}

// MARK: Appearance

private struct AppearanceSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                PrompterPreview(appearance: settings.appearance, width: min(settings.prompterSize?.width ?? 420, 500))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }

            Section {
                Picker("Font", selection: $settings.appearance.fontDesign) {
                    ForEach(PrompterFontDesign.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                LabeledContent("Text size") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.appearance.fontSize.rounded(to: 1), in: PrompterAppearance.fontSizes)
                            .accessibilityLabel("Text size")
                            .accessibilityValue("\(Int(settings.appearance.fontSize)) points")
                        Text("\(Int(settings.appearance.fontSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                }

                Picker("Line spacing", selection: $settings.appearance.lineSpacing) {
                    ForEach(PrompterLineSpacing.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker(selection: $settings.appearance.letterSpacing) {
                    ForEach(PrompterLetterSpacing.allCases) { Text($0.label).tag($0) }
                } label: {
                    Text("Letter spacing")
                    Text("Wide spacing can make words easier to tell apart, which helps many people with dyslexia.")
                }
                .pickerStyle(.segmented)

                Picker("Text color", selection: $settings.appearance.textColor) {
                    ForEach(PrompterTextColor.allCases) { color in
                        Label { Text(color.label) } icon: { Image(nsImage: Swatch.image(color.color)) }
                            .tag(color)
                    }
                }
            }

            Section {
                Toggle(isOn: $settings.voiceGlowEnabled) {
                    Text("Voice glow")
                    Text("A soft light under the prompter that brightens while you speak, so you can tell it hears you.")
                }
                if settings.voiceGlowEnabled {
                    Picker("Glow color", selection: $settings.voiceGlow) {
                        ForEach(VoiceGlowStyle.allCases) { style in
                            Label { Text(style.label) } icon: { Image(nsImage: Swatch.image(style.swatch)) }
                                .tag(style)
                        }
                    }
                }
            }
        }
        .settingsPane()
    }
}

/// A small colour sample for menus, drawn as a non-template image so the menu keeps its colour.
private enum Swatch {
    static func image(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let disc = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            NSColor.black.setFill()
            disc.fill()
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 3.5, dy: 3.5)).fill()
            NSColor.separatorColor.setStroke()
            disc.lineWidth = 1
            disc.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Real prompter text on a black stage: a dimmed line already read, the word being read, and what comes next.
struct PrompterPreview: View {
    let appearance: PrompterAppearance
    var width: CGFloat = 420

    static let sample = ScriptParser.parse("""
    Thank you all for being here. This year we set out to make something simpler, and I want to show you what that meant for the people who use it every day. [pause] Let me start with a story.
    """)

    var body: some View {
        PreviewText(appearance: appearance)
            .frame(width: width, height: (appearance.lineHeight * 3.9).rounded())
            .background(Color.black, in: RoundedRectangle(cornerRadius: Theme.Metric.bodyRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Metric.bodyRadius, style: .continuous))
            .environment(\.colorScheme, .dark)
            .accessibilityElement()
            .accessibilityLabel("Preview of the prompter")
            .accessibilityValue("\(appearance.fontDesign.label) font, \(Int(appearance.fontSize)) points, \(appearance.lineSpacing.label.lowercased()) line spacing, \(appearance.letterSpacing.label.lowercased()) letter spacing, \(appearance.textColor.label.lowercased()) text")
    }

    private struct PreviewText: NSViewRepresentable {
        let appearance: PrompterAppearance

        func makeNSView(context: Context) -> Host { Host() }

        func updateNSView(_ view: Host, context: Context) {
            view.show(appearance)
        }

        /// Keeps the reading position on the second line whatever the size and width.
        final class Host: NSView {
            private let text = PrompterTextView(frame: .zero)
            private var shown: PrompterAppearance?

            init() {
                super.init(frame: .zero)
                addSubview(text)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

            func show(_ appearance: PrompterAppearance) {
                guard appearance != shown else { return }
                shown = appearance
                text.setContent(tokens: PrompterPreview.sample.tokens, visible: 0..<PrompterPreview.sample.tokens.count, appearance: appearance)
                needsLayout = true
            }

            override func layout() {
                super.layout()
                text.frame = bounds
                text.layoutSubtreeIfNeeded()
                // The start of the second line: a line already read above it, the current word, then what is next.
                // Mid-line positions would scroll part of a line away, as the real prompter does while reading.
                if let position = text.position(line: 1, word: 0) { text.show(position: position) }
            }
        }
    }
}

// MARK: Shared pieces

/// A short explanation under a setting, with an optional action. Used for problems the user can fix.
struct InlineNote<Actions: View>: View {
    let message: String
    let actions: Actions

    init(_ message: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
            }
            actions
        }
        .font(.callout)
    }
}

extension View {
    /// A grouped form that is as tall as its content, so the Settings window fits each tab.
    func settingsPane() -> some View {
        formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
    }

    func settingsFooter() -> some View {
        font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Binding where Value: BinaryFloatingPoint {
    /// Snaps a slider to steps without the tick marks a stepped Slider draws.
    func rounded(to step: Value) -> Binding<Value> {
        Binding(get: { wrappedValue }, set: { wrappedValue = ($0 / step).rounded() * step })
    }
}

extension String {
    var abbreviatingHome: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        // Inside the sandbox, home is the app's container; show the real home as ~ instead.
        let realHome = home.components(separatedBy: "/Library/Containers/").first ?? home
        return hasPrefix(realHome) ? "~" + dropFirst(realHome.hasSuffix("/") ? realHome.count - 1 : realHome.count) : self
    }
}
