import AppKit
import SwiftUI

struct TrafficLightInset: NSViewRepresentable {
    func makeNSView(context: Context) -> TrafficLightAnchor {
        TrafficLightAnchor()
    }

    func updateNSView(_ view: TrafficLightAnchor, context: Context) {
        view.apply()
    }
}

final class TrafficLightAnchor: NSView {
    private var observers: [any NSObjectProtocol] = []
    private var titleObservation: NSKeyValueObservation?

    private static let leading: CGFloat = 24
    private static let top: CGFloat = 21
    private static let spacing: CGFloat = 20

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        titleObservation = nil
        guard let window else {
            return
        }
        titleObservation = window.observe(\.title) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.apply()
            }
        }
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didEndLiveResizeNotification,
        ]
        for name in names {
            let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.apply()
                }
            }
            observers.append(observer)
        }
        apply()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        DispatchQueue.main.async { [weak self] in
            self?.apply()
        }
    }

    func apply() {
        guard let window, !window.styleMask.contains(.fullScreen) else {
            return
        }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons = kinds.compactMap { window.standardWindowButton($0) }
        guard buttons.count == kinds.count, let container = buttons[0].superview?.superview else {
            return
        }
        let buttonHeight = buttons[0].frame.height
        let containerHeight = buttonHeight + Self.top * 2
        var frame = container.frame
        frame.size.height = containerHeight
        frame.origin.y = window.frame.height - containerHeight
        if container.frame != frame {
            container.frame = frame
        }
        for (index, button) in buttons.enumerated() {
            let origin = NSPoint(x: Self.leading + CGFloat(index) * Self.spacing, y: Self.top)
            if button.frame.origin != origin {
                button.setFrameOrigin(origin)
            }
        }
    }
}
