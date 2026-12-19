import SwiftUI

struct ShortcutSettings: View {
    @Bindable var model: AppModel
    @State private var recording: ShortcutAction?
    @State private var rejection: (action: ShortcutAction, reason: ShortcutRejection)?
    @State private var keyMonitor: Any?

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent(action.title) {
                        ShortcutField(
                            text: action.display(model.settings.shortcut(for: action)),
                            spoken: action.spoken(model.settings.shortcut(for: action)),
                            title: action.title,
                            isRecording: recording == action,
                            hasProblem: message(for: action) != nil
                        ) {
                            recording == action ? endRecording() : beginRecording(action)
                        }
                    }
                    if let message = message(for: action) {
                        InlineNote(message)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("These work in any app while Eyeline is open. Click a shortcut and press the new keys, or press Escape to keep the old one.")
                        .settingsFooter()
                    HStack {
                        Spacer()
                        Button("Restore Defaults") {
                            endRecording()
                            rejection = nil
                            model.restoreDefaultShortcuts()
                        }
                        .disabled(ShortcutAction.allCases.allSatisfy { model.settings.shortcut(for: $0) == $0.defaultCombo })
                    }
                }
            }
        }
        .settingsPane()
        .onDisappear { endRecording() }
    }

    private func message(for action: ShortcutAction) -> String? {
        if let rejection, rejection.action == action { return rejection.reason.message }
        return model.shortcutProblems[action]
    }

    private func beginRecording(_ action: ShortcutAction) {
        endRecording()
        rejection = nil
        recording = action
        // The old shortcuts would swallow the keys being typed, so they pause until recording ends.
        model.suspendShortcuts()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event, for: action)
            return nil
        }
    }

    private func handle(_ event: NSEvent, for action: ShortcutAction) {
        let modifiers = KeyCombo.Modifiers(event.modifierFlags)
        if event.keyCode == 53, modifiers.isEmpty {
            rejection = nil
            endRecording()
            return
        }
        switch action.validate(KeyCombo(keyCode: event.keyCode, modifiers: modifiers), against: model.settings.shortcuts) {
        case .success(let combo):
            rejection = nil
            endRecording()
            model.setShortcut(combo, for: action)
        case .failure(let reason):
            rejection = (action, reason)
            NSSound.beep()
        }
    }

    private func endRecording() {
        guard recording != nil || keyMonitor != nil else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recording = nil
        model.registerShortcuts()
    }
}

/// Shows a shortcut as keys. Clicking it, or pressing Space while it has focus, starts recording a new one.
private struct ShortcutField: View {
    let text: String
    let spoken: String
    let title: String
    let isRecording: Bool
    let hasProblem: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(isRecording ? "Type a shortcut" : text)
                .font(isRecording ? .callout : .body.monospacedDigit())
                .foregroundStyle(isRecording ? .secondary : .primary)
                .frame(minWidth: 96)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(isRecording ? 0.5 : 1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isRecording ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1.5)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isRecording ? "Waiting for a new shortcut" : spoken + (hasProblem ? ", not working" : ""))
        .accessibilityHint(isRecording ? "Press the new keys, or Escape to cancel" : "Press to change")
        .help(isRecording ? "Press the new keys, or Escape to cancel" : "Click to change")
    }
}
