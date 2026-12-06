import Carbon.HIToolbox
import Foundation

enum HotKeyError: Error, Equatable {
    case taken
    case failed(Int)
}

@MainActor
protocol HotKeyRegistering: AnyObject {
    func register(_ shortcut: CaptureShortcut, onPress: @escaping @MainActor () -> Void) throws(HotKeyError)
    func unregister()
}

@MainActor
final class CarbonHotKeys: HotKeyRegistering {
    private static let signature: OSType = 0x504C_4350
    private static let identifier: UInt32 = 1
    private static weak var active: CarbonHotKeys?

    private var reference: EventHotKeyRef?
    private var registered: CaptureShortcut?
    private var handler: EventHandlerRef?
    private var onPress: (@MainActor () -> Void)?

    func register(_ shortcut: CaptureShortcut, onPress: @escaping @MainActor () -> Void) throws(HotKeyError) {
        if registered == shortcut, reference != nil {
            self.onPress = onPress
            return
        }
        try installHandlerIfNeeded()
        var created: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: Self.signature, id: Self.identifier)
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode),
            shortcut.carbonModifiers,
            identifier,
            GetApplicationEventTarget(),
            0,
            &created
        )
        guard status == noErr, let created else {
            throw status == OSStatus(eventHotKeyExistsErr) ? .taken : .failed(Int(status))
        }
        if let reference {
            UnregisterEventHotKey(reference)
        }
        reference = created
        registered = shortcut
        self.onPress = onPress
    }

    func unregister() {
        if let reference {
            UnregisterEventHotKey(reference)
        }
        reference = nil
        registered = nil
        onPress = nil
    }

    fileprivate func firePress() {
        onPress?()
    }

    private func installHandlerIfNeeded() throws(HotKeyError) {
        guard handler == nil else {
            return
        }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var installed: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyHandler,
            1,
            &spec,
            nil,
            &installed
        )
        guard status == noErr else {
            throw .failed(Int(status))
        }
        handler = installed
        Self.active = self
    }

    static func deliverPress() {
        active?.firePress()
    }
}

private nonisolated func carbonHotKeyHandler(
    _ call: EventHandlerCallRef?,
    _ event: EventRef?,
    _ context: UnsafeMutableRawPointer?
) -> OSStatus {
    Task { @MainActor in
        CarbonHotKeys.deliverPress()
    }
    return noErr
}
