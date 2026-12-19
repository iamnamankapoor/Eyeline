import AppKit
import Carbon.HIToolbox

/// Presentation clickers send Page Up and Page Down. While a session runs and Eyeline has the keyboard, those move
/// between cards. Arrow keys do too while the prompter itself has the keyboard. Keys typed into text are left alone.
/// Reading keys while another app is in front would need Accessibility permission, which Eyeline does not ask for;
/// the global shortcuts cover that case.
/// Lives as long as the app.
final class ClickerKeys {
    private var monitor: Any?

    init(model: AppModel) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak model] event in
            guard let model, let session = model.session, model.isPrompterVisible,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            let window = NSApp.keyWindow
            if window?.firstResponder is NSText { return event }
            let onPrompter = window is PrompterPanel
            switch Int(event.keyCode) {
            case kVK_PageDown:
                session.nextSection()
            case kVK_PageUp:
                session.previousSection()
            case kVK_RightArrow where onPrompter, kVK_DownArrow where onPrompter:
                session.nextSection()
            case kVK_LeftArrow where onPrompter, kVK_UpArrow where onPrompter:
                session.previousSection()
            default:
                return event
            }
            return nil
        }
    }
}
