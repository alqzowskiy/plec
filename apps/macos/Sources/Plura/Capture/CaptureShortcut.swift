import AppKit
import Carbon.HIToolbox
import Foundation

nonisolated struct CaptureShortcut: Equatable, Hashable, Sendable {
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int

        static let control = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let shift = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)

        static let all: Modifiers = [.control, .option, .shift, .command]
        static let qualifying: Modifiers = [.control, .option, .command]
    }

    enum Problem: Error, Equatable, Sendable {
        case missingModifier
        case modifierKey
        case unknownKey
    }

    static let standard = CaptureShortcut(keyCode: kVK_Space, modifiers: [.option])

    private static let modifierKeyCodes: Set<Int> = [
        kVK_Command, kVK_Shift, kVK_CapsLock, kVK_Option, kVK_Control,
        kVK_RightCommand, kVK_RightShift, kVK_RightOption, kVK_RightControl, kVK_Function,
    ]

    var keyCode: Int
    var modifiers: Modifiers

    func validate() throws(Problem) {
        guard (0...127).contains(keyCode) else {
            throw .unknownKey
        }
        guard !Self.modifierKeyCodes.contains(keyCode) else {
            throw .modifierKey
        }
        guard !modifiers.isDisjoint(with: Modifiers.qualifying) else {
            throw .missingModifier
        }
    }

    var isValid: Bool {
        (try? validate()) != nil
    }

    var carbonModifiers: UInt32 {
        var flags: UInt32 = 0
        if modifiers.contains(.command) {
            flags |= UInt32(cmdKey)
        }
        if modifiers.contains(.shift) {
            flags |= UInt32(shiftKey)
        }
        if modifiers.contains(.option) {
            flags |= UInt32(optionKey)
        }
        if modifiers.contains(.control) {
            flags |= UInt32(controlKey)
        }
        return flags
    }

    var modifierGlyphs: String {
        var glyphs = ""
        if modifiers.contains(.control) {
            glyphs += "\u{2303}"
        }
        if modifiers.contains(.option) {
            glyphs += "\u{2325}"
        }
        if modifiers.contains(.shift) {
            glyphs += "\u{21E7}"
        }
        if modifiers.contains(.command) {
            glyphs += "\u{2318}"
        }
        return glyphs
    }

    var displayString: String {
        modifierGlyphs + Self.keyName(for: keyCode)
    }

    static func keyName(for keyCode: Int) -> String {
        if let named = namedKeys[keyCode] {
            return named
        }
        return translatedName(for: keyCode) ?? "#\(keyCode)"
    }

    private static let namedKeys: [Int: String] = {
        var names: [Int: String] = [
            kVK_Space: "Space",
            kVK_Return: "\u{21A9}",
            kVK_ANSI_KeypadEnter: "\u{2324}",
            kVK_Tab: "\u{21E5}",
            kVK_Delete: "\u{232B}",
            kVK_ForwardDelete: "\u{2326}",
            kVK_Escape: "\u{238B}",
            kVK_LeftArrow: "\u{2190}",
            kVK_RightArrow: "\u{2192}",
            kVK_UpArrow: "\u{2191}",
            kVK_DownArrow: "\u{2193}",
            kVK_Home: "\u{2196}",
            kVK_End: "\u{2198}",
            kVK_PageUp: "\u{21DE}",
            kVK_PageDown: "\u{21DF}",
        ]
        let functionKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        for (offset, code) in functionKeys.enumerated() {
            names[code] = "F\(offset + 1)"
        }
        return names
    }()

    private static func translatedName(for keyCode: Int) -> String? {
        guard
            let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else {
            return nil
        }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
            layout,
            UInt16(keyCode),
            UInt16(kUCKeyActionDisplay),
            0,
            UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState,
            characters.count,
            &length,
            &characters
        )
        guard status == noErr, length > 0 else {
            return nil
        }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}

extension CaptureShortcut {
    init?(event: NSEvent) {
        guard event.type == .keyDown else {
            return nil
        }
        var modifiers: Modifiers = []
        let flags = event.modifierFlags
        if flags.contains(.control) {
            modifiers.insert(.control)
        }
        if flags.contains(.option) {
            modifiers.insert(.option)
        }
        if flags.contains(.shift) {
            modifiers.insert(.shift)
        }
        if flags.contains(.command) {
            modifiers.insert(.command)
        }
        self.init(keyCode: Int(event.keyCode), modifiers: modifiers)
    }
}

extension CaptureShortcut.Problem {
    var message: String {
        switch self {
        case .missingModifier: CaptureStrings.Settings.needsModifier
        case .modifierKey, .unknownKey: CaptureStrings.Settings.needsKey
        }
    }
}

nonisolated struct CaptureShortcutStore {
    static let enabledKey = "capture.shortcut.enabled"
    static let keyCodeKey = "capture.shortcut.keyCode"
    static let modifiersKey = "capture.shortcut.modifiers"
    static let menuBarKey = "capture.menuBar.visible"

    let defaults: UserDefaults

    var isEnabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    var showsMenuBarItem: Bool {
        get { defaults.object(forKey: Self.menuBarKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.menuBarKey) }
    }

    var shortcut: CaptureShortcut {
        get {
            guard
                let keyCode = defaults.object(forKey: Self.keyCodeKey) as? Int,
                let modifiers = defaults.object(forKey: Self.modifiersKey) as? Int
            else {
                return .standard
            }
            let stored = CaptureShortcut(
                keyCode: keyCode,
                modifiers: CaptureShortcut.Modifiers(rawValue: modifiers).intersection(.all)
            )
            return stored.isValid ? stored : .standard
        }
        nonmutating set {
            defaults.set(newValue.keyCode, forKey: Self.keyCodeKey)
            defaults.set(newValue.modifiers.rawValue, forKey: Self.modifiersKey)
        }
    }
}
