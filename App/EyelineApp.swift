import SwiftUI

/// `--mcp-stdio` runs the bridge for AI tools that launch a command, before anything of the app starts.
@main
enum Launch {
    static func main() {
        if CommandLine.arguments.contains("--mcp-stdio") { MCPStdioBridge.runAndExit() }
        EyelineApp.main()
    }
}

struct EyelineApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        Window("Eyeline", id: "library") {
            LibraryView(model: model)
                .frame(minWidth: 760, minHeight: 480)
                .modifier(LaunchActions(model: model))
        }
        .defaultSize(width: 980, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Script") { model.newScript() }.keyboardShortcut("n")
                Button("Import…") { model.presentImportPanel() }.keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .importExport) {
                Button("Export…") { model.presentExportPanel() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.draft == nil)
            }
            CommandGroup(after: .saveItem) {
                Menu("Revert To") {
                    ForEach(model.recentVersions) { version in
                        Button(VersionBrowser.label(for: version.date)) { model.showVersions(selecting: version.url) }
                    }
                    if !model.recentVersions.isEmpty { Divider() }
                    Button("Browse All Versions…") { model.showVersions() }
                }
                .disabled(model.draft == nil)
            }
            CommandGroup(after: .textEditing) {
                Button("Search All Scripts") {
                    model.showLibrary?()
                    model.searchFocusRequest += 1
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            }
            CommandMenu("Prompter") {
                PrompterCommands(model: model)
            }
            CommandGroup(after: .sidebar) {
                Toggle("Show Prompter Preview", isOn: Bindable(model.settings).showsEditorPreview)
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .disabled(model.draft == nil)
                Button("Show Scripts Folder") { NSWorkspace.shared.open(model.scriptsFolder) }
            }
            CommandGroup(replacing: .help) {
                Button("Show the Introduction") {
                    model.introduction.show()
                    model.showLibrary?()
                }
            }
        }

        Settings {
            SettingsView(model: model)
        }

        MenuBarExtra {
            MenuBarMenu(model: model)
        } label: {
            MenuBarIcon(model: model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel.launch()
    private var windows: WindowCoordinator?
    private var clickerKeys: ClickerKeys?

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if CommandLine.arguments.contains("--self-test") { SelfTest.runAndExit() }
        #endif
        if let appearance = LaunchOptions.current.appearance { NSApp.appearance = NSAppearance(named: appearance) }
        windows = WindowCoordinator(settings: model.settings)
        clickerKeys = ClickerKeys(model: model)
        model.connect()
    }

    #if DEBUG
    private var standIn: NSWindow?

    /// With the display asleep behind a locked screen, SwiftUI may not present the library at launch, and a scripted
    /// run (`--simulate`) would wait for it forever. In development builds, after a moment, host the same library view
    /// in a window of our own so the run and its snapshots go ahead.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard LaunchOptions.current.simulation != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [self] in
            guard !NSApp.windows.contains(where: { $0.identifier?.rawValue.contains("library") == true }) else { return }
            let controller = NSHostingController(rootView: LibraryView(model: model).frame(minWidth: 760, minHeight: 480).modifier(LaunchActions(model: model)))
            controller.sceneBridgingOptions = [.toolbars, .title]
            controller.sizingOptions = []
            let window = NSWindow(contentViewController: controller)
            window.identifier = NSUserInterfaceItemIdentifier("library-stand-in")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.setContentSize(NSSize(width: 980, height: 640))
            window.center()
            window.makeKeyAndOrderFront(nil)
            standIn = window
        }
    }
    #endif

    /// Quitting mid-session keeps the pace measured so far.
    func applicationWillTerminate(_ notification: Notification) {
        if let pace = model.session?.measuredPace { model.settings.recordPace(pace) }
    }

    /// Closing the library leaves Eyeline running in the menu bar, with any prompter still up.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening Eyeline again, from the Dock or Finder, brings the library back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows || model.isPrompterVisible { model.showLibrary?() }
        return true
    }
}

/// The Prompter menu. Each item shows its global shortcut as it is currently set.
private struct PrompterCommands: View {
    let model: AppModel

    var body: some View {
        let noSession = model.session == nil
        Button(model.isPrompterVisible ? "Stop Prompter" : "Start Prompter") { model.togglePrompter() }
            .globalShortcut(model.settings.shortcut(for: .togglePrompter))
            .disabled(model.draft == nil && !model.isPrompterVisible)
        Divider()
        Button("Play or Pause") { model.perform(.playPause) }
            .globalShortcut(model.settings.shortcut(for: .playPause))
            .disabled(noSession)
        Button("Faster") { model.perform(.faster) }
            .globalShortcut(model.settings.shortcut(for: .faster))
            .disabled(noSession)
        Button("Slower") { model.perform(.slower) }
            .globalShortcut(model.settings.shortcut(for: .slower))
            .disabled(noSession)
        Divider()
        let cards = model.session?.showsCards ?? (model.draft?.layout == .cards)
        Button(cards ? "Next Card" : "Next Section") { model.perform(.nextSection) }
            .globalShortcut(model.settings.shortcut(for: .nextSection))
            .disabled(noSession)
        Button(cards ? "Previous Card" : "Previous Section") { model.perform(.previousSection) }
            .globalShortcut(model.settings.shortcut(for: .previousSection))
            .disabled(noSession)
        Button(cards ? "Go to Card…" : "Go to Section…") { model.perform(.quickJump) }
            .globalShortcut(model.settings.shortcut(for: .quickJump))
            .disabled(model.draft == nil && noSession)
        Button("Back to Where You Were") { model.perform(.goBack) }
            .globalShortcut(model.settings.shortcut(for: .goBack))
            .disabled(model.session?.canGoBack != true)
    }
}

extension View {
    /// Shows a global hot key next to a menu item. Carbon takes the key press first, so the action runs once.
    @ViewBuilder func globalShortcut(_ combo: KeyCombo) -> some View {
        if let key = combo.keyEquivalent {
            keyboardShortcut(KeyboardShortcut(key, modifiers: combo.modifiers.eventModifiers))
        } else {
            self
        }
    }
}

/// Applies launch arguments once the library window exists, since opening Settings needs a view.
private struct LaunchActions: ViewModifier {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    /// The library window can close and open again; launch arguments apply to the first time only.
    private static var applied = false

    func body(content: Content) -> some View {
        content.onAppear {
            model.presentSettings = { openSettings() }
            model.showLibrary = { [openWindow] in MenuBarMenu.show(openWindow) }
            guard !Self.applied else { return }
            Self.applied = true
            let options = LaunchOptions.current
            if options.cards { model.draft?.layout = .cards }
            // First launch: the prompter shows up by itself with the sample script, before anything is asked.
            if options.startsPrompter || model.introduction.isShowing { model.startPrompter() }
            if options.plays { model.session?.isPlaying = true }
            if options.hovers { model.session?.isHovering = true }
            if let tab = options.settingsTab {
                model.settingsTab = tab
                openSettings()
            }
            #if DEBUG
            if let simulation = options.simulation { ReadingSimulation.run(simulation, model: model) }
            #endif
        }
    }
}
