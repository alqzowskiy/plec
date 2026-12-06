import AppKit

@MainActor
enum TestWindowConcealer {
    private static var observers: [any NSObjectProtocol] = []

    static func installIfRunningTests() {
        guard AppEnvironment.isRunningTests, observers.isEmpty else {
            return
        }
        let names: [Notification.Name] = [
            NSWindow.didUpdateNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didExposeNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
        ]
        for name in names {
            let observer = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: nil
            ) { notification in
                guard let window = notification.object as? NSWindow else {
                    return
                }
                MainActor.assumeIsolated {
                    conceal(window)
                }
            }
            observers.append(observer)
        }
    }

    static func conceal(_ window: NSWindow) {
        if window.alphaValue != 0 {
            window.alphaValue = 0
        }
        if !window.ignoresMouseEvents {
            window.ignoresMouseEvents = true
        }
        if window.hasShadow {
            window.hasShadow = false
        }
    }
}
