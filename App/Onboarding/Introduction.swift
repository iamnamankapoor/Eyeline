import AVFoundation
import Observation

/// The first-run walkthrough: three things to try, ticked off by what the prompter actually does.
@Observable
final class Introduction {
    enum Step: CaseIterable, Identifiable {
        case followAlong, goOffScript, skipAhead

        var id: Self { self }

        /// What ticks this step off.
        var milestone: PrompterSession.Milestone {
            switch self {
            case .followAlong: .followedVoice
            case .goOffScript: .heldOffScript
            case .skipAhead: .foundPlace
            }
        }

        func instruction(shortcut: String) -> String {
            switch self {
            case .followAlong: "Press \(shortcut) and read the first lines aloud"
            case .goOffScript: "Now say something that is not in the script"
            case .skipAhead: "Skip ahead to any later paragraph and keep reading"
            }
        }

        /// One line on what the user just saw, shown once the step is done.
        var explanation: String {
            switch self {
            case .followAlong: "It moved with your voice, not a timer."
            case .goOffScript: "It held still until you came back to the script."
            case .skipAhead: "It found your place from your words."
            }
        }
    }

    private(set) var isShowing: Bool
    private(set) var reached: Set<PrompterSession.Milestone> = []
    @ObservationIgnored private let settings: AppSettings

    init(settings: AppSettings, forceShow: Bool = false) {
        self.settings = settings
        isShowing = forceShow || !settings.introductionFinished
    }

    var isComplete: Bool { Step.allCases.allSatisfy { reached.contains($0.milestone) } }
    /// The first step not done yet. Steps can be done in any order; this is the one the panel asks for.
    var currentStep: Step? { Step.allCases.first { !reached.contains($0.milestone) } }

    func isDone(_ step: Step) -> Bool { reached.contains(step.milestone) }

    func record(_ milestone: PrompterSession.Milestone) {
        guard isShowing, !reached.contains(milestone) else { return }
        reached.insert(milestone)
    }

    /// From the Help menu: start again from the first step.
    func show() {
        reached = []
        isShowing = true
    }

    /// Finished or dismissed. It does not come back unless asked for from the Help menu.
    func finish() {
        isShowing = false
        settings.introductionFinished = true
    }

    static var microphoneDenied: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }
}
