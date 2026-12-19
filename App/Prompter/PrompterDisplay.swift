import AppKit

/// Which display the prompter appears on. Automatic is the built-in display, where the camera is. A choice is
/// remembered for each set of connected displays, so a desk with an external display and a laptop on its own each
/// keep their own.
enum PrompterDisplay {
    struct Option: Identifiable, Equatable {
        /// Stays the same when the display is unplugged and plugged in again.
        var id: String
        var name: String
        var screen: NSScreen
    }

    /// The connected displays, each with an identity built from its vendor, model and serial number.
    @MainActor static var options: [Option] {
        var seen: [String: Int] = [:]
        return NSScreen.screens.map { screen in
            let display = screen.displayID
            let base = "\(CGDisplayVendorNumber(display))-\(CGDisplayModelNumber(display))-\(CGDisplaySerialNumber(display))"
            seen[base, default: 0] += 1
            // Two identical displays without serial numbers are told apart by order.
            let id = seen[base] == 1 ? base : "\(base)#\(seen[base]!)"
            return Option(id: id, name: screen.localizedName, screen: screen)
        }
    }

    /// The set of connected displays, as a key for remembering a choice.
    @MainActor static var arrangement: String {
        options.map(\.id).sorted().joined(separator: "+")
    }

    /// The display chosen for the current set of displays, or nil for automatic.
    @MainActor static func choice(in settings: AppSettings) -> String? {
        let id = settings.prompterDisplays[arrangement]
        return options.contains { $0.id == id } ? id : nil
    }

    @MainActor static func setChoice(_ id: String?, in settings: AppSettings) {
        settings.prompterDisplays[arrangement] = id
        NotificationCenter.default.post(name: choiceChanged, object: nil)
    }

    /// Posted when the choice changes, so a prompter that is showing moves at once.
    static let choiceChanged = Notification.Name("app.eyeline.prompterDisplayChanged")

    /// Where the prompter goes now, and the display's identity when it was chosen rather than automatic.
    @MainActor static func screen(in settings: AppSettings) -> (screen: NSScreen?, chosen: Option?) {
        if let id = choice(in: settings), let option = options.first(where: { $0.id == id }) { return (option.screen, option) }
        return (NSScreen.prompterDefault, nil)
    }

    /// What Automatic means on this Mac, for Settings.
    @MainActor static var automaticDescription: String {
        NSScreen.screens.contains { $0.safeAreaInsets.top > 0 } ? "The built-in display, where the camera is" : "The main display"
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
