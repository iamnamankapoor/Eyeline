import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A key and the modifiers held with it, as Carbon hot keys and the settings store need it.
nonisolated struct KeyCombo: Hashable, Sendable {
    struct Modifiers: OptionSet, Hashable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let shift = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)

        init(rawValue: Int) { self.rawValue = rawValue }

        init(_ flags: NSEvent.ModifierFlags) {
            var result: Modifiers = []
            if flags.contains(.control) { result.insert(.control) }
            if flags.contains(.option) { result.insert(.option) }
            if flags.contains(.shift) { result.insert(.shift) }
            if flags.contains(.command) { result.insert(.command) }
            self = result
        }

        /// A global shortcut needs one of these, or it would steal ordinary typing.
        var hasCommandKey: Bool { !intersection([.control, .option, .command]).isEmpty }

        var carbonFlags: UInt32 {
            var result: UInt32 = 0
            if contains(.control) { result |= UInt32(controlKey) }
            if contains(.option) { result |= UInt32(optionKey) }
            if contains(.shift) { result |= UInt32(shiftKey) }
            if contains(.command) { result |= UInt32(cmdKey) }
            return result
        }

        var eventModifiers: SwiftUI.EventModifiers {
            var result: SwiftUI.EventModifiers = []
            if contains(.control) { result.insert(.control) }
            if contains(.option) { result.insert(.option) }
            if contains(.shift) { result.insert(.shift) }
            if contains(.command) { result.insert(.command) }
            return result
        }

        /// In the order macOS menus draw them.
        var symbols: String {
            (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
        }

        var spokenNames: [String] {
            [(Modifiers.control, "Control"), (.option, "Option"), (.shift, "Shift"), (.command, "Command")].filter { contains($0.0) }.map(\.1)
        }
    }

    var keyCode: UInt16
    var modifiers: Modifiers

    var plist: [String: Int] { ["key": Int(keyCode), "modifiers": modifiers.rawValue] }

    init(keyCode: UInt16, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(plist: [String: Int]) {
        guard let key = plist["key"], let modifiers = plist["modifiers"], (0..<128).contains(key) else { return nil }
        self.init(keyCode: UInt16(key), modifiers: Modifiers(rawValue: modifiers))
    }

    /// "⌃⌥Space"
    var display: String { modifiers.symbols + Self.keyName(keyCode) }
    /// "Control Option Space", for VoiceOver.
    var spoken: String { (modifiers.spokenNames + [Self.spokenKeyName(keyCode)]).joined(separator: " ") }

    var keyEquivalent: KeyEquivalent? {
        if let special = Self.specialKeys[keyCode] { return special.equivalent }
        guard let character = Self.character(for: keyCode)?.lowercased().first else { return nil }
        return KeyEquivalent(character)
    }

    // MARK: Key names

    private struct SpecialKey {
        var symbol: String
        var spoken: String
        var equivalent: KeyEquivalent?
    }

    private static let specialKeys: [UInt16: SpecialKey] = [
        UInt16(kVK_Space): SpecialKey(symbol: "Space", spoken: "Space", equivalent: .space),
        UInt16(kVK_Return): SpecialKey(symbol: "↩", spoken: "Return", equivalent: .return),
        UInt16(kVK_Tab): SpecialKey(symbol: "⇥", spoken: "Tab", equivalent: .tab),
        UInt16(kVK_Delete): SpecialKey(symbol: "⌫", spoken: "Delete", equivalent: .delete),
        UInt16(kVK_ForwardDelete): SpecialKey(symbol: "⌦", spoken: "Forward Delete", equivalent: .deleteForward),
        UInt16(kVK_Escape): SpecialKey(symbol: "⎋", spoken: "Escape", equivalent: .escape),
        UInt16(kVK_LeftArrow): SpecialKey(symbol: "←", spoken: "Left Arrow", equivalent: .leftArrow),
        UInt16(kVK_RightArrow): SpecialKey(symbol: "→", spoken: "Right Arrow", equivalent: .rightArrow),
        UInt16(kVK_DownArrow): SpecialKey(symbol: "↓", spoken: "Down Arrow", equivalent: .downArrow),
        UInt16(kVK_UpArrow): SpecialKey(symbol: "↑", spoken: "Up Arrow", equivalent: .upArrow),
        UInt16(kVK_Home): SpecialKey(symbol: "↖", spoken: "Home", equivalent: .home),
        UInt16(kVK_End): SpecialKey(symbol: "↘", spoken: "End", equivalent: .end),
        UInt16(kVK_PageUp): SpecialKey(symbol: "⇞", spoken: "Page Up", equivalent: .pageUp),
        UInt16(kVK_PageDown): SpecialKey(symbol: "⇟", spoken: "Page Down", equivalent: .pageDown),
        UInt16(kVK_F1): SpecialKey(symbol: "F1", spoken: "F1"), UInt16(kVK_F2): SpecialKey(symbol: "F2", spoken: "F2"),
        UInt16(kVK_F3): SpecialKey(symbol: "F3", spoken: "F3"), UInt16(kVK_F4): SpecialKey(symbol: "F4", spoken: "F4"),
        UInt16(kVK_F5): SpecialKey(symbol: "F5", spoken: "F5"), UInt16(kVK_F6): SpecialKey(symbol: "F6", spoken: "F6"),
        UInt16(kVK_F7): SpecialKey(symbol: "F7", spoken: "F7"), UInt16(kVK_F8): SpecialKey(symbol: "F8", spoken: "F8"),
        UInt16(kVK_F9): SpecialKey(symbol: "F9", spoken: "F9"), UInt16(kVK_F10): SpecialKey(symbol: "F10", spoken: "F10"),
        UInt16(kVK_F11): SpecialKey(symbol: "F11", spoken: "F11"), UInt16(kVK_F12): SpecialKey(symbol: "F12", spoken: "F12"),
    ]

    static func keyName(_ keyCode: UInt16) -> String {
        specialKeys[keyCode]?.symbol ?? character(for: keyCode)?.uppercased() ?? "Key \(keyCode)"
    }

    private static func spokenKeyName(_ keyCode: UInt16) -> String {
        specialKeys[keyCode]?.spoken ?? character(for: keyCode)?.uppercased() ?? "Key \(keyCode)"
    }

    /// The character a key types on the current keyboard layout, so ⌃⌥B reads correctly on any layout.
    private static func character(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> String? in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
            guard status == noErr, length > 0 else { return nil }
            let text = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }
}

/// Everything that has a global shortcut. The table of defaults, titles and keys lives here and nowhere else.
nonisolated enum ShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case togglePrompter, playPause, faster, slower, nextSection, previousSection, goBack, jumpToSection, quickJump

    var id: String { rawValue }

    var title: String {
        switch self {
        case .togglePrompter: "Show or hide the prompter"
        case .playPause: "Play or pause"
        case .faster: "Faster"
        case .slower: "Slower"
        case .nextSection: "Next section"
        case .previousSection: "Previous section"
        case .goBack: "Back to where you were"
        case .jumpToSection: "Go to section 1 to 9"
        case .quickJump: "Go to a card or section"
        }
    }

    private static let chord: KeyCombo.Modifiers = [.control, .option]
    static let digitKeys: [UInt16] = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9].map(UInt16.init)

    var defaultCombo: KeyCombo {
        let key: Int = switch self {
        case .togglePrompter: kVK_ANSI_H
        case .playPause: kVK_Space
        case .faster: kVK_UpArrow
        case .slower: kVK_DownArrow
        case .nextSection: kVK_RightArrow
        case .previousSection: kVK_LeftArrow
        case .goBack: kVK_ANSI_B
        case .jumpToSection: kVK_ANSI_1
        case .quickJump: kVK_ANSI_J
        }
        return KeyCombo(keyCode: UInt16(key), modifiers: Self.chord)
    }

    /// Section jumps take only modifiers from their binding; the keys are always 1 to 9.
    var takesModifiersOnly: Bool { self == .jumpToSection }

    /// The hot keys a binding registers, in order. For section jumps, index n is section n + 1.
    func combos(for binding: KeyCombo) -> [KeyCombo] {
        takesModifiersOnly ? Self.digitKeys.map { KeyCombo(keyCode: $0, modifiers: binding.modifiers) } : [binding]
    }

    func display(_ binding: KeyCombo) -> String {
        takesModifiersOnly ? binding.modifiers.symbols + "1–9" : binding.display
    }

    func spoken(_ binding: KeyCombo) -> String {
        takesModifiersOnly ? (binding.modifiers.spokenNames + ["1 to 9"]).joined(separator: " ") : binding.spoken
    }
}

/// Why a key press cannot become a shortcut.
nonisolated enum ShortcutRejection: Error, Equatable {
    case needsModifier
    case needsDigit
    case usedBy(ShortcutAction)

    var message: String {
        switch self {
        case .needsModifier: "Hold Control, Option or Command with the key."
        case .needsDigit: "Hold the modifiers and press a number from 1 to 9."
        case .usedBy(let action): "That shortcut is already used for “\(action.title.lowercasedFirst)”."
        }
    }
}

nonisolated extension ShortcutAction {
    /// Checks a pressed combination against the rules and against Eyeline's other shortcuts.
    func validate(_ combo: KeyCombo, against table: [ShortcutAction: KeyCombo]) -> Result<KeyCombo, ShortcutRejection> {
        guard combo.modifiers.hasCommandKey else { return .failure(.needsModifier) }
        if takesModifiersOnly && !Self.digitKeys.contains(combo.keyCode) { return .failure(.needsDigit) }
        let wanted = Set(combos(for: combo))
        for other in ShortcutAction.allCases where other != self {
            let theirs = other.combos(for: table[other] ?? other.defaultCombo)
            if !wanted.isDisjoint(with: theirs) { return .failure(.usedBy(other)) }
        }
        return .success(combo)
    }
}

nonisolated extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
