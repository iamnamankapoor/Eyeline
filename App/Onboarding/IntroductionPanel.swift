import SwiftUI

/// The introduction, docked at the bottom of the library sidebar. Not a modal: the script stays in view,
/// and every step ticks itself off from what the prompter does.
struct IntroductionPanel: View {
    let model: AppModel
    /// Bumped when Eyeline comes back to the front, so a microphone allowed in System Settings shows up at once.
    @State private var activations = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var introduction: Introduction { model.introduction }
    private var shortcut: String { ShortcutAction.playPause.display(model.settings.shortcut(for: .playPause)) }
    private var microphoneDenied: Bool {
        _ = activations
        return Introduction.microphoneDenied || model.session?.voiceProblem == .microphoneDenied
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                header
                if microphoneDenied {
                    withoutMicrophone
                } else {
                    ForEach(Introduction.Step.allCases) { step in
                        stepRow(step)
                    }
                    if introduction.isComplete { closing }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 14)
        }
        .background(.bar)
        .animation(reduceMotion ? nil : Theme.Motion.settle, value: introduction.reached)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in activations += 1 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Introduction")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Three things to try")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                introduction.finish()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Close the introduction. You can open it again from the Help menu.")
            .accessibilityLabel("Close the introduction")
        }
    }

    private func stepRow(_ step: Introduction.Step) -> some View {
        let done = introduction.isDone(step)
        let current = introduction.currentStep == step
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? AnyShapeStyle(.tint) : AnyShapeStyle(current ? .secondary : .tertiary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(step.instruction(shortcut: shortcut))
                    .foregroundStyle(current ? .primary : .secondary)
                if done {
                    Text(step.explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if current && step == .followAlong {
                    // Said before macOS asks for the microphone, so the request makes sense when it comes.
                    Text("Eyeline listens so the prompter can follow your words. What it hears stays on this Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if model.session?.isPlaying != true {
                        Button("Start Reading") { model.startReading() }
                            .controlSize(.regular)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : current ? "Next" : "Not done yet")
    }

    private var closing: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("That is the whole idea. Now try it with your own words.")
                .lineLimit(2, reservesSpace: true)
            finishButtons
        }
    }

    private var withoutMicrophone: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Eyeline cannot hear you, so the prompter scrolls at a steady speed instead.")
            } icon: {
                Image(systemName: "mic.slash").foregroundStyle(.secondary)
            }
            Text("Press \(shortcut) to start or pause it, and hover over it to change the speed. To have it follow your voice, allow the microphone for Eyeline.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Open Privacy Settings") { SystemSettings.open(.microphone) }
            finishButtons
        }
    }

    /// Side by side when the sidebar is wide enough, stacked when it is not, so nothing pushes past its edge.
    private var finishButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack { writeButton; importButton; doneButton }
            VStack(alignment: .leading) { writeButton; HStack { importButton; doneButton } }
        }
    }

    /// For a script already written elsewhere: Word, PDF, PowerPoint notes and the rest.
    private var importButton: some View {
        Button("Import…") {
            introduction.finish()
            model.presentImportPanel()
        }
        .help("Bring in a script you already have, from Word, PDF, PowerPoint speaker notes or a text file")
    }

    private var writeButton: some View {
        Button("Write Your Own Script") {
            introduction.finish()
            model.newScript()
        }
        .buttonStyle(.borderedProminent)
    }

    private var doneButton: some View {
        Button("Done") { introduction.finish() }
    }
}
