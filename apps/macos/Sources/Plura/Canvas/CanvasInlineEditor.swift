import AppKit

final class CanvasEditorContainer: NSView {
    override var isFlipped: Bool {
        true
    }
}

final class CanvasInlineEditor: NSObject, NSTextViewDelegate {
    enum Target: Equatable {
        case note(String)
        case sectionLabel(String)
        case edgeLabel(String)

        var nodeId: String? {
            switch self {
            case .note(let id), .sectionLabel(let id): id
            case .edgeLabel: nil
            }
        }

        var edgeId: String? {
            if case .edgeLabel(let id) = self {
                return id
            }
            return nil
        }
    }

    struct Style {
        var font: NSFont
        var textColor: NSColor
        var background: CGColor?
        var alignment: NSTextAlignment
        var cornerRadius: CGFloat
        var inset: CGSize
        var lineHeight: CGFloat
    }

    let target: Target
    let isDraft: Bool
    let originalText: String
    let container = CanvasEditorContainer()
    let textView = NSTextView(frame: .zero)
    private let style: Style
    private let commitsOnReturn: Bool
    private let privateUndoManager = UndoManager()
    private var finished = false
    var worldFrame: CGRect
    var onFinish: (CanvasInlineEditor, String, Bool) -> Void = { _, _, _ in }
    var onTextChange: (CanvasInlineEditor) -> Void = { _ in }

    init(target: Target, isDraft: Bool, text: String, worldFrame: CGRect, style: Style, commitsOnReturn: Bool) {
        self.target = target
        self.isDraft = isDraft
        self.originalText = text
        self.worldFrame = worldFrame
        self.style = style
        self.commitsOnReturn = commitsOnReturn
        super.init()
        container.wantsLayer = true
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = style.background
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = style.alignment
        paragraph.minimumLineHeight = style.lineHeight
        paragraph.maximumLineHeight = style.lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.focusRingType = .none
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainerInset = style.inset
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = style.font
        textView.textColor = style.textColor
        textView.insertionPointColor = style.textColor
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [.font: style.font, .foregroundColor: style.textColor, .paragraphStyle: paragraph]
        textView.string = text
        textView.textStorage?.setAttributes(textView.typingAttributes, range: NSRange(location: 0, length: (text as NSString).length))
        textView.delegate = self
        textView.setAccessibilityLabel(text)
        container.addSubview(textView)
    }

    func install(in view: NSView, viewport: CanvasViewport) {
        view.addSubview(container)
        updatePlacement(viewport: viewport)
        view.window?.makeFirstResponder(textView)
        if commitsOnReturn {
            textView.selectAll(nil)
        } else {
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        }
    }

    func updatePlacement(viewport: CanvasViewport) {
        container.frame = viewport.viewRect(worldFrame)
        container.bounds = CGRect(origin: .zero, size: worldFrame.size)
        container.layer?.cornerRadius = style.cornerRadius * viewport.scale
        textView.frame = CGRect(origin: .zero, size: worldFrame.size)
    }

    func finish(commit: Bool, returningFocusTo view: NSView?) {
        guard !finished else { return }
        finished = true
        let text = textView.string
        if let view, view.window?.firstResponder === textView {
            view.window?.makeFirstResponder(view)
        }
        container.removeFromSuperview()
        onFinish(self, text, commit)
    }

    var isFinished: Bool {
        finished
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        privateUndoManager
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let canvas = container.superview
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            finish(commit: !commitsOnReturn, returningFocusTo: canvas)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let commandHeld = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
            if commitsOnReturn || commandHeld {
                finish(commit: true, returningFocusTo: canvas)
                return true
            }
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)), commitsOnReturn {
            finish(commit: true, returningFocusTo: canvas)
            return true
        }
        return false
    }

    func textDidEndEditing(_ notification: Notification) {
        finish(commit: true, returningFocusTo: nil)
    }

    func textDidChange(_ notification: Notification) {
        onTextChange(self)
    }
}
