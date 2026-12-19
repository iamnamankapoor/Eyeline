import AppKit
@preconcurrency import ScreenCaptureKit

enum ScreenShareTestResult {
    /// The top-centre of the prompter's display, as capture sees it, and its size in points.
    case captured(CGImage, CGSize)
    case needsPermission
    case failed(String)
}

extension AppModel {
    /// Captures the area around the prompter through ScreenCaptureKit, the way a meeting app would.
    /// If no prompter is open, one is shown with the sample script for the moment of the capture.
    func runScreenShareTest(askForPermission: Bool) async -> ScreenShareTestResult {
        guard CGPreflightScreenCaptureAccess() else {
            if askForPermission { CGRequestScreenCaptureAccess() }
            return .needsPermission
        }

        let temporary = visiblePrompter == nil ? PrompterController(session: PrompterSession(script: SampleScript.script, settings: settings)) : nil
        if let temporary {
            temporary.show()
            // Give the window server a few frames to draw it.
            try? await Task.sleep(for: .milliseconds(400))
        }
        defer { temporary?.hide() }

        guard let prompter = temporary ?? visiblePrompter, let screen = prompter.screen,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return .failed("Eyeline could not find the display the prompter is on.")
        }

        // The prompter with some of the menu bar and screen around it, so the picture is easy to place.
        let region = prompter.panelFrame.insetBy(dx: -80, dy: -36).intersection(screen.frame)
        let sourceRect = CGRect(x: region.minX - screen.frame.minX, y: screen.frame.maxY - region.maxY, width: region.width, height: region.height)

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                return .failed("Eyeline could not find the display the prompter is on.")
            }
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = sourceRect
            configuration.width = Int(sourceRect.width * screen.backingScaleFactor)
            configuration.height = Int(sourceRect.height * screen.backingScaleFactor)
            configuration.showsCursor = false
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            return .captured(image, sourceRect.size)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
