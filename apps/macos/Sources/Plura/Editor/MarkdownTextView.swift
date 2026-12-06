import AppKit
import Carbon.HIToolbox

enum MarkdownMouseAction {
    case immediate(() -> Void)
    case onClick(() -> Void)
}

final class MarkdownTextView: NSTextView {
    weak var controller: MarkdownEditorController?
    var placeholder = "" {
        didSet { needsDisplay = true }
    }

    private(set) var contentHeight: CGFloat = MarkdownTheme.shared.lineHeight
    private var pendingRevealRange: NSRange?
    private var hoverTrackingArea: NSTrackingArea?
    private let revealMargin: CGFloat = 48

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: contentHeight)
    }

    override var acceptsFirstResponder: Bool { true }

    func setContentHeight(_ height: CGFloat) {
        guard abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        invalidateIntrinsicContentSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged {
            controller?.containerWidthDidChange()
        }
        if let range = pendingRevealRange {
            pendingRevealRange = nil
            revealRange(range)
        }
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        guard window != nil else { return }
        if controller?.isInsideEdit == true {
            pendingRevealRange = range
            return
        }
        revealRange(range)
    }

    func takePendingReveal() -> NSRange? {
        defer { pendingRevealRange = nil }
        return pendingRevealRange
    }

    func revealRange(_ range: NSRange) {
        guard window != nil, let length = textStorage?.length,
            let rect = controller?.caretRect(at: min(NSMaxRange(range), length))
        else { return }
        if rect.maxY > bounds.maxY + 0.5 {
            pendingRevealRange = range
        }
        scrollToVisible(rect.insetBy(dx: 0, dy: -revealMargin))
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard textStorage?.length == 0, !placeholder.isEmpty else { return }
        var attributes = MarkdownTheme.shared.typingAttributes
        attributes[.foregroundColor] = NSColor.placeholderTextColor
        let origin = textContainerOrigin
        let width = max(0, bounds.width - origin.x * 2)
        NSAttributedString(string: placeholder, attributes: attributes)
            .draw(with: NSRect(x: origin.x, y: origin.y, width: width, height: bounds.height), options: [.usesLineFragmentOrigin])
    }

    override func didChangeText() {
        super.didChangeText()
        if (textStorage?.length ?? 0) <= 1 { needsDisplay = true }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if flags == .command {
            switch Int(event.keyCode) {
            case kVK_ANSI_B:
                toggleMarkdownBold(nil)
                return true
            case kVK_ANSI_I:
                toggleMarkdownItalic(nil)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func toggleMarkdownBold(_ sender: Any?) {
        controller?.toggleEmphasis(.strong)
    }

    @objc func toggleMarkdownItalic(_ sender: Any?) {
        controller?.toggleEmphasis(.emphasis)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let action = controller?.mouseAction(at: point, event: event) {
            switch action {
            case .immediate(let perform):
                perform()
                return
            case .onClick(let perform):
                if waitForClick(startingWith: event) {
                    perform()
                    return
                }
            }
        }
        super.mouseDown(with: event)
    }

    private func waitForClick(startingWith event: NSEvent) -> Bool {
        guard let window else { return false }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp { return true }
            let distance = hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y)
            if distance > 3 { return false }
        }
        return false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateCursor(at: event.locationInWindow, modifiers: event.modifierFlags)
    }

    override func cursorUpdate(with event: NSEvent) {
        if pointsAtAction(event.locationInWindow, modifiers: event.modifierFlags) {
            NSCursor.pointingHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        updateCursor(at: window.mouseLocationOutsideOfEventStream, modifiers: event.modifierFlags)
    }

    private func pointsAtAction(_ windowPoint: NSPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        let point = convert(windowPoint, from: nil)
        guard bounds.contains(point) else { return false }
        return controller?.showsPointingHand(at: point, modifiers: modifiers) ?? false
    }

    private func updateCursor(at windowPoint: NSPoint, modifiers: NSEvent.ModifierFlags) {
        let point = convert(windowPoint, from: nil)
        guard bounds.contains(point) else { return }
        if pointsAtAction(windowPoint, modifiers: modifiers) {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        controller?.appearanceDidChange()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        controller?.windowDidChange()
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { controller?.closeCompletion() }
        return resigned
    }
}
