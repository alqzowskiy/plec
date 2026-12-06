import AppKit
import Carbon.HIToolbox
import SwiftUI

final class CaptureTextView: NSTextView {
    static let fontSize: CGFloat = 20
    static let maxLines = 6

    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?

    static func makeScrollView(accessibilityLabel: String = "") -> (NSScrollView, CaptureTextView) {
        let textView = CaptureTextView(usingTextLayoutManager: false)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: fontSize)
        textView.textColor = .labelColor
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.setAccessibilityLabel(accessibilityLabel)
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = textView
        return (scrollView, textView)
    }

    override func keyDown(with event: NSEvent) {
        let isReturn = Int(event.keyCode) == kVK_Return || Int(event.keyCode) == kVK_ANSI_KeypadEnter
        guard isReturn, isEditable, !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.shift) || modifiers.contains(.option) {
            insertNewlineIgnoringFieldEditor(nil)
        } else {
            onSubmit?()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        let font = font ?? .systemFont(ofSize: Self.fontSize)
        guard let layoutManager, let container = textContainer else {
            return ceil(font.boundingRectForFont.height)
        }
        if abs(frame.width - width) > 0.5 {
            setFrameSize(NSSize(width: width, height: frame.height))
        }
        layoutManager.ensureLayout(for: container)
        var height = layoutManager.usedRect(for: container).height
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty {
            height = max(height, extra.maxY)
        }
        let lineHeight = layoutManager.defaultLineHeight(for: font)
        return ceil(min(max(height, lineHeight), lineHeight * CGFloat(Self.maxLines)))
    }
}

struct CaptureTextEditor: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let model: CapturePanelModel

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let (scrollView, textView) = CaptureTextView.makeScrollView(
            accessibilityLabel: CaptureStrings.Panel.editorLabel
        )
        textView.delegate = context.coordinator
        textView.string = text
        model.focusEditor = { [weak textView] selectsAll in
            guard let textView, let window = textView.window else {
                return
            }
            window.makeFirstResponder(textView)
            if selectsAll {
                textView.selectAll(nil)
            }
        }
        Task { @MainActor [weak textView] in
            textView?.window?.makeFirstResponder(textView)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? CaptureTextView else {
            return
        }
        context.coordinator.text = $text
        if textView.string != text {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        textView.isEditable = isEditable
        textView.onSubmit = {
            Task {
                await model.save()
            }
        }
        textView.onCancel = {
            model.cancel()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = nsView.documentView as? CaptureTextView else {
            return nil
        }
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 540
        return CGSize(width: proposed, height: textView.fittingHeight(forWidth: proposed))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }
            text.wrappedValue = textView.string
        }
    }
}
