import AppKit
import Observation

/// Keeps Eyeline's windows in line with two rules:
/// the Dock icon shows only while the library or settings are open, and those windows follow their own capture setting.
final class WindowCoordinator {
    private let settings: AppSettings
    private var pending = false

    init(settings: AppSettings) {
        self.settings = settings
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSApplication.didBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(windowsChanged), name: name, object: nil)
        }
        followCaptureSetting()
    }

    /// Windows the user works in: the library and settings. Not the prompter panel, menus or the menu bar item.
    private static func isDeskWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.styleMask.contains(.titled) && window.canBecomeMain
    }

    @objc private func windowsChanged() {
        // A closing window is still visible when it says so; look again once it has gone.
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.update()
        }
    }

    private func update() {
        let desk = NSApp.windows.filter(Self.isDeskWindow)
        let showing = desk.contains { $0.isVisible || $0.isMiniaturized }
        let policy: NSApplication.ActivationPolicy = showing ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if policy == .regular { NSApp.activate() }
        }
        applySharing()
    }

    private func applySharing() {
        let sharing = settings.libraryWindowSharingType
        for window in NSApp.windows where Self.isDeskWindow(window) && window.sharingType != sharing {
            window.sharingType = sharing
        }
    }

    private func followCaptureSetting() {
        withObservationTracking {
            _ = settings.libraryWindowSharingType
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.applySharing()
                self?.followCaptureSetting()
            }
        }
    }
}
