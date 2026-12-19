import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts. Carbon hot keys work in the sandbox and need no Accessibility permission.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var references: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1
    private var installed = false

    /// Returns `noErr`, or the Carbon status when the combination could not be taken,
    /// usually `eventHotKeyExistsErr` because another app already owns it.
    @discardableResult
    func register(_ combo: KeyCombo, handler: @escaping () -> Void) -> OSStatus {
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(combo.keyCode), combo.modifiers.carbonFlags, EventHotKeyID(signature: 0x4F46_424B, id: id), GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return status == noErr ? OSStatus(eventInternalErr) : status }
        handlers[id] = handler
        references.append(reference)
        return noErr
    }

    func unregisterAll() {
        references.forEach { UnregisterEventHotKey($0) }
        references = []
        handlers = [:]
    }

    fileprivate func fire(_ id: UInt32) { handlers[id]?() }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let id = hotKey.id
            // Carbon delivers hot key events on the main thread.
            MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
