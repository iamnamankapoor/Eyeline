import SwiftUI

struct PrivacySettings: View {
    @Bindable var model: AppModel
    @State private var test: TestState = .idle

    enum TestState {
        case idle
        case running
        case finished(ScreenShareTestResult)
    }

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Hide the prompter from screen sharing and screenshots", isOn: $settings.hidesFromCapture)
                Toggle(isOn: $settings.hidesLibraryFromCapture) {
                    Text("Hide the library and settings windows too")
                    Text("With this on, these windows jump instead of gliding when you minimize them or go full screen, because macOS cannot animate a hidden window.")
                }
                if AppSettings.captureVisibleOverride {
                    InlineNote("EYELINE_CAPTURE_VISIBLE is set for this run, so Eyeline can be captured whatever this says.")
                }
            } footer: {
                Text("Whether this works depends on the meeting app. Many leave hidden windows out when you share your whole screen, but not all do. Sharing a single window instead of your screen is the reliable option.")
                    .settingsFooter()
            }

            Section {
                LabeledContent {
                    Button("See What a Screen Share Sees") { run(askForPermission: true) }
                        .disabled(isRunning)
                } label: {
                    Text("Check it yourself")
                    Text("Takes a picture of the top of your screen with the prompter showing.")
                }
                resultView
            }

            Section {
                Label("Your scripts and your voice stay on this Mac. Speech is recognized on this Mac, and Eyeline collects no analytics.", systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
        }
        .settingsPane()
        .onAppear {
            if LaunchOptions.current.runsCaptureTest { run(askForPermission: false) }
        }
    }

    private var isRunning: Bool {
        if case .running = test { true } else { false }
    }

    @ViewBuilder private var resultView: some View {
        switch test {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Taking a picture…").foregroundStyle(.secondary)
            }
        case .finished(.captured(let image, let size)):
            VStack(alignment: .leading, spacing: 10) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(size, contentMode: .fit)
                    .frame(maxWidth: 500)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
                    .accessibilityLabel("Picture of the top of your screen, as a screen share would capture it")
                Text("If you can read the script in this picture, people you share your screen with can too.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("The picture was taken just now through macOS screen capture and is not saved.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .finished(.needsPermission):
            InlineNote("To take this picture, Eyeline needs Screen Recording permission. It uses it only for this check. After you allow it, quit and reopen Eyeline.") {
                Button("Open Privacy Settings") { SystemSettings.open(.screenRecording) }
            }
        case .finished(.failed(let reason)):
            InlineNote("The picture could not be taken. \(reason)") {
                Button("Try Again") { run(askForPermission: true) }
            }
        }
    }

    private func run(askForPermission: Bool) {
        test = .running
        Task {
            test = .finished(await model.runScreenShareTest(askForPermission: askForPermission))
        }
    }
}
