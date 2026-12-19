import SwiftUI

/// The menu bar item. With the library closed it is the way back into Eyeline, so it offers the essentials:
/// the prompter, how it moves, the library and settings.
struct MenuBarMenu: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let session = model.session
        Text(model.draft.map { "Script: \($0.title)" } ?? "No script selected")

        Button(model.isPrompterVisible ? "Hide Prompter" : "Show Prompter") { model.togglePrompter() }
            .globalShortcut(model.settings.shortcut(for: .togglePrompter))
            .disabled(model.draft == nil && !model.isPrompterVisible)
        Button(session?.isPlaying == true ? "Pause" : "Play") { model.perform(.playPause) }
            .globalShortcut(model.settings.shortcut(for: .playPause))
            .disabled(session == nil)

        Divider()

        Picker("How It Moves", selection: Binding(
            get: { session?.mode ?? model.settings.defaultMode },
            set: { mode in
                if let session { session.mode = mode } else { model.settings.defaultMode = mode }
            }
        )) {
            ForEach(PrompterSession.Mode.allCases) { mode in Text(mode.label).tag(mode) }
        }

        Divider()

        Button("Show Library") { Self.show(openWindow) }
        Button("Phone Remote…") {
            model.settingsTab = .connect
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            openSettings()
        }
        Button("Settings…") {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")

        Divider()

        Button("Quit Eyeline") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    static func show(_ openWindow: OpenWindowAction) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        openWindow(id: "library")
    }
}

/// The menu bar icon: a screen with its top band filled while the prompter is showing, empty while it is not.
struct MenuBarIcon: View {
    let model: AppModel

    var body: some View {
        Image(systemName: model.isPrompterVisible ? "rectangle.topthird.inset.filled" : "menubar.rectangle")
            .accessibilityLabel("Eyeline")
            .accessibilityValue(model.isPrompterVisible ? "Prompter showing" : "Prompter hidden")
    }
}
