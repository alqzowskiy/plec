import AppKit
import SwiftUI

nonisolated enum CapturePlacement {
    static let width: CGFloat = 580

    static func frame(size: CGSize, in visibleFrame: CGRect) -> CGRect {
        let inset = min(max(visibleFrame.height * 0.16, 60), 220)
        return CGRect(
            x: (visibleFrame.midX - size.width / 2).rounded(),
            y: (visibleFrame.maxY - inset - size.height).rounded(),
            width: size.width,
            height: size.height
        )
    }

    static func resized(_ frame: CGRect, to size: CGSize) -> CGRect {
        CGRect(
            x: (frame.midX - size.width / 2).rounded(),
            y: frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    static func targetIndex(mouse: CGPoint, frames: [CGRect], underTests: Bool) -> Int? {
        if underTests {
            return frames.count > 1 ? 1 : nil
        }
        return screenIndex(containing: mouse, in: frames) ?? (frames.isEmpty ? nil : 0)
    }

    static func screenIndex(containing point: CGPoint, in frames: [CGRect]) -> Int? {
        frames.firstIndex { frame in
            point.x >= frame.minX && point.x <= frame.maxX && point.y >= frame.minY && point.y <= frame.maxY
        }
    }
}

final class CapturePanel: NSPanel {
    var onResignKey: (() -> Void)?
    var onCancel: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: CapturePlacement.width, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        title = CaptureStrings.Panel.title
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .utilityWindow
        if AppEnvironment.isRunningTests {
            TestWindowConcealer.conceal(self)
        }
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
final class CapturePanelController {
    private let model: CapturePanelModel
    private let panel = CapturePanel()
    private let hosting: NSHostingView<CapturePanelView>
    private let refreshSpaces: () -> Void
    private(set) var isShowing = false

    init(model: CapturePanelModel, refreshSpaces: @escaping () -> Void) {
        self.model = model
        self.refreshSpaces = refreshSpaces
        hosting = NSHostingView(rootView: CapturePanelView(model: model))
        panel.contentView = hosting
        panel.onResignKey = { [weak self] in
            self?.panelResignedKey()
        }
        panel.onCancel = { [weak self] in
            self?.model.cancel()
        }
        model.onSaved = { [weak self] in
            self?.hide()
        }
        model.onCancel = { [weak self] in
            self?.hide()
        }
        model.onSizeChange = { [weak self] size in
            self?.resize(to: size)
        }
    }

    func toggle() {
        if !isShowing {
            show()
        } else if panel.isKeyWindow {
            hide()
        } else {
            focus()
        }
    }

    func show() {
        guard let screen = targetScreen() else {
            return
        }
        refreshSpaces()
        model.prepareForPresentation()
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let frame = CapturePlacement.frame(size: size, in: screen.visibleFrame)
        panel.setFrame(frame, display: false)
        isShowing = true
        bringToFront()
        model.focusEditor?(true)
    }

    func hide() {
        guard isShowing else {
            return
        }
        isShowing = false
        panel.orderOut(nil)
    }

    private func focus() {
        bringToFront()
        model.focusEditor?(false)
    }

    private func bringToFront() {
        if AppEnvironment.isRunningTests {
            TestWindowConcealer.conceal(panel)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        let index = CapturePlacement.targetIndex(
            mouse: NSEvent.mouseLocation,
            frames: screens.map(\.frame),
            underTests: AppEnvironment.isRunningTests
        )
        return index.map { screens[$0] }
    }

    private func resize(to size: CGSize) {
        guard isShowing, size.width > 0, size.height > 0 else {
            return
        }
        panel.setFrame(CapturePlacement.resized(panel.frame, to: size), display: true)
        panel.invalidateShadow()
    }

    private func panelResignedKey() {
        guard isShowing, !model.isSaving else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self, isShowing, !panel.isKeyWindow, !model.isSaving else {
                return
            }
            hide()
        }
    }
}
