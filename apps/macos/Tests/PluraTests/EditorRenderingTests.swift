import AppKit
import Testing

@testable import Plura

@MainActor
@Suite
struct EditorStylerTests {
    let styler = MarkdownStyler()
    let appearance = NSAppearance(named: .aqua)!

    func styled(_ line: String, selection: NSRange? = nil, context: MarkdownLineContext = .text) -> NSAttributedString {
        let string = line + "\n"
        return styler.attributedParagraph(
            MarkdownParagraphInput(
                string: string,
                contentLength: (line as NSString).length,
                context: context,
                selection: selection,
                isLastLine: false,
                mathBlock: nil,
                appearance: appearance
            )
        )
    }

    func font(_ string: NSAttributedString, at index: Int) -> NSFont? {
        string.attribute(.font, at: index, effectiveRange: nil) as? NSFont
    }

    func attachment(_ string: NSAttributedString, at index: Int) -> NSTextAttachment? {
        string.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment
    }

    func attachmentCount(_ string: NSAttributedString) -> Int {
        var count = 0
        string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if value != nil { count += 1 }
        }
        return count
    }

    @Test
    func styledParagraphKeepsTheSourceLength() {
        for line in ["## Title", "- [ ] task with $x^2$", "a **b** [[c|d]] `e` $f$ ~~g~~", "> quote", "---", "1. one"] {
            #expect(styled(line).length == (line as NSString).length + 1)
            #expect(styled(line, selection: NSRange(location: 1, length: 0)).length == (line as NSString).length + 1)
        }
    }

    @Test
    func headingMarkersHideAwayFromTheCaretAndDimOnIt() {
        let hidden = styled("## Title")
        #expect((font(hidden, at: 0)?.pointSize ?? 99) < 1)
        #expect(font(hidden, at: 3)?.pointSize == MarkdownTheme.shared.headingSize(level: 2))
        let revealed = styled("## Title", selection: NSRange(location: 5, length: 0))
        #expect(font(revealed, at: 0)?.pointSize == MarkdownTheme.shared.headingSize(level: 2))
        #expect(revealed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == MarkdownTheme.shared.markerColor)
    }

    @Test
    func inlineFormulaRendersOnlyWhileTheCaretIsOutside() {
        let line = "energy $E = mc^2$ holds"
        let rendered = styled(line)
        #expect(attachment(rendered, at: 7) != nil)
        #expect(rendered.attributedSubstring(from: NSRange(location: 7, length: 1)).string == "\u{FFFC}")
        let editing = styled(line, selection: NSRange(location: 10, length: 0))
        #expect(attachmentCount(editing) == 0)
        let besideIt = styled(line, selection: NSRange(location: 17, length: 0))
        #expect(attachment(besideIt, at: 7) != nil)
    }

    @Test
    func dollarAmountsStayPlainText() {
        #expect(attachmentCount(styled("A GPU costs $5 and a TPU $10 per hour")) == 0)
    }

    @Test
    func brokenFormulaStaysSourceWithAnErrorTint() {
        let broken = styled("bad $\\frac{a}{$ here")
        #expect(attachmentCount(broken) == 0)
        #expect(broken.attribute(.markdownInlineBackground, at: 5, effectiveRange: nil) as? MarkdownInlineBackground == .error)
    }

    @Test
    func taskCheckboxBecomesAnAttachmentUntilTheCaretReachesTheMarker() {
        #expect(attachment(styled("- [ ] write"), at: 2) != nil)
        #expect(attachmentCount(styled("- [ ] write", selection: NSRange(location: 0, length: 0))) == 0)
        #expect(attachment(styled("- [ ] write", selection: NSRange(location: 9, length: 0)), at: 2) != nil)
    }

    @Test
    func codeLinesUseTheMonospacedFaceWithoutMarkdownStyling() {
        let code = styled("let x = **y**", context: .codeContent)
        #expect(font(code, at: 8)?.isFixedPitch == true)
        #expect(font(code, at: 10)?.isFixedPitch == true)
        #expect(code.attribute(.markdownBlockDecoration, at: 0, effectiveRange: nil) as? MarkdownBlockDecoration == .codeBlock(isFirst: false, isLast: false))
    }

    @Test
    func aliasedWikilinkShowsOnlyItsAlias() {
        let link = styled("see [[Entropy|the note]]")
        #expect((font(link, at: 6)?.pointSize ?? 99) < 1)
        #expect(link.attribute(.foregroundColor, at: 14, effectiveRange: nil) as? NSColor == MarkdownTheme.shared.accentColor)
    }
}

@MainActor
@Suite
struct EditorControllerTests {
    func makeController(_ text: String) -> MarkdownEditorController {
        let controller = MarkdownEditorController()
        controller.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 100)
        controller.setText(text)
        return controller
    }

    @Test
    func externalChangeKeepsTheCaretAndDoesNotPublish() {
        let controller = makeController("first line\nsecond line")
        var published: [String] = []
        controller.onTextChange = { published.append($0) }
        controller.textView.setSelectedRange(NSRange(location: 14, length: 0))
        controller.setText("first line, edited elsewhere\nsecond line")
        #expect(controller.textView.string == "first line, edited elsewhere\nsecond line")
        #expect(controller.textView.selectedRange() == NSRange(location: 32, length: 0))
        #expect(published.isEmpty)
        controller.setText("first line, edited elsewhere\nsecond line")
        #expect(published.isEmpty)
    }

    @Test
    func returnInAListContinuesItAndPublishesTheText() {
        let controller = makeController("- milk")
        var published: [String] = []
        controller.onTextChange = { published.append($0) }
        controller.textView.setSelectedRange(NSRange(location: 6, length: 0))
        controller.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        controller.performDeferredWork()
        #expect(controller.textView.string == "- milk\n- ")
        #expect(published.last == "- milk\n- ")
        #expect(controller.textView.selectedRange() == NSRange(location: 9, length: 0))
        #expect(controller.currentText == controller.textView.string)
    }

    @Test
    func programmaticEditsAreSeparateUndoSteps() throws {
        let controller = makeController("- [ ] task\nhello")
        let textView = controller.textView
        let undo = try #require(textView.undoManager)
        undo.groupsByEvent = false
        func event(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
            controller.performDeferredWork()
        }
        textView.setSelectedRange(NSRange(location: 16, length: 0))
        event { textView.insertText("!", replacementRange: textView.selectedRange()) }
        event {
            controller.apply(MarkdownTextEdit(range: NSRange(location: 3, length: 1), replacement: "x", selection: textView.selectedRange()))
        }
        #expect(textView.string == "- [x] task\nhello!")
        undo.undo()
        #expect(textView.string == "- [ ] task\nhello!")
        undo.undo()
        #expect(textView.string == "- [ ] task\nhello")
        undo.redo()
        undo.redo()
        #expect(textView.string == "- [x] task\nhello!")
    }

    @Test
    func contentHeightFollowsTheText() {
        let controller = makeController("one line")
        let single = controller.textView.contentHeight
        #expect(single >= MarkdownTheme.shared.lineHeight)
        controller.textView.setSelectedRange(NSRange(location: 8, length: 0))
        for _ in 0..<5 {
            controller.textView.insertText("\nmore", replacementRange: controller.textView.selectedRange())
        }
        controller.performDeferredWork()
        #expect(controller.textView.contentHeight >= single + 5 * MarkdownTheme.shared.lineHeight - 1)
        controller.setText("one line")
        controller.performDeferredWork()
        #expect(controller.textView.contentHeight == single)
    }
}
