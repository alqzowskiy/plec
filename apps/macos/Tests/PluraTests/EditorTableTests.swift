import AppKit
import Testing

@testable import Plura

@Suite
struct EditorTableSyntaxTests {
    private func alignments(_ line: String) -> [MarkdownTableAlignment]? {
        let units = Array(line.utf16)
        return MarkdownTableSyntax.alignments(units: units, start: 0, end: units.count)
    }

    private func cells(_ line: String) -> [String] {
        MarkdownTableModel.cells(of: line)
    }

    @Test
    func alignmentComesFromTheDelimiterRow() {
        #expect(alignments("|---|:--|:-:|--:|") == [.none, .left, .center, .right])
        #expect(alignments("| :--- | ---: |") == [.left, .right])
        #expect(alignments("--- | ---") == [.none, .none])
        #expect(alignments("---") == nil)
        #expect(alignments("| -- | x |") == nil)
        #expect(alignments("| : |") == nil)
    }

    @Test
    func escapedPipesStayInsideTheCell() {
        #expect(cells("| a \\| b | c |") == ["a \\| b", "c"])
        #expect(cells("| ends with \\\\| c |") == ["ends with \\\\", "c"])
    }

    @Test
    func pipesInsideCodeSpansAndWikilinksDoNotSplitCells() {
        #expect(cells("| `x | y` | z |") == ["`x | y`", "z"])
        #expect(cells("| ``a ` | b`` | z |") == ["``a ` | b``", "z"])
        #expect(cells("| [[Note|alias]] | z |") == ["[[Note|alias]]", "z"])
        #expect(cells("| `unclosed | z |") == ["`unclosed", "z"])
    }

    @Test
    func outerPipesAreOptional() {
        #expect(cells("a | b") == ["a", "b"])
        #expect(cells("| a | b") == ["a", "b"])
        #expect(cells("|  |") == [""])
    }

    @Test
    func tableDirectlyAfterAParagraphStartsAtItsHeaderRow() {
        let structure = MarkdownStructure("Intro paragraph\n| a | b |\n| - | - |\n| 1 | 2 |\nloose row\n\nafter")
        #expect(structure.contexts == [.text, .tableHeader, .tableDelimiter, .tableRow, .tableRow, .text, .text])
        #expect(structure.tableBlockLines(around: 3) == 1...4)
        #expect(structure.tableBlockLines(around: 0) == nil)
    }

    @Test
    func mismatchedDelimitersSetextHeadingsAndCodeAreNotTables() {
        #expect(MarkdownStructure("| a | b |\n| - |").contexts == [.text, .text])
        #expect(MarkdownStructure("Title\n---").contexts == [.text, .text])
        #expect(
            MarkdownStructure("```\n| a |\n| - |\n```").contexts == [.codeFenceOpen, .codeContent, .codeContent, .codeFenceClose]
        )
    }

    @Test
    func tablesEndAtOtherBlocksAndBackToBackTablesStaySeparate() {
        #expect(MarkdownStructure("| a |\n| - |\n| 1 |\n# Heading").contexts == [.tableHeader, .tableDelimiter, .tableRow, .text])
        let two = MarkdownStructure("| a |\n| - |\n\n| b |\n| - |\n| 2 |")
        #expect(two.contexts == [.tableHeader, .tableDelimiter, .text, .tableHeader, .tableDelimiter, .tableRow])
        #expect(two.tableBlockLines(around: 1) == 0...1)
        #expect(two.tableBlockLines(around: 5) == 3...5)
    }

    @Test
    func raggedRowsKeepTheirCells() throws {
        let model = try #require(MarkdownTableModel("| a | b | c |\n|---|---|---|\n| 1 |\n| 1 | 2 | 3 | 4 |"))
        #expect(model.header == ["a", "b", "c"])
        #expect(model.rows == [["1"], ["1", "2", "3", "4"]])
        #expect(model.alignments == [.none, .none, .none])
    }

    @Test
    func displayWidthCountsWideCharactersAsTwoColumns() {
        #expect(MarkdownTableSyntax.displayWidth("abc") == 3)
        #expect(MarkdownTableSyntax.displayWidth("\u{6F22}\u{5B57}") == 4)
        #expect(MarkdownTableSyntax.displayWidth("e\u{301}") == 1)
        #expect(MarkdownTableSyntax.displayWidth("\u{1F44D}") == 2)
        #expect(MarkdownTableSyntax.displayWidth("\u{041F}\u{0440}\u{0438}") == 3)
    }

    @Test
    func columnsShrinkToFitTheTextWidth() {
        let widths = MarkdownTableLayout.fit([80, 400, 600], into: 600, minimum: 56)
        #expect(widths[0] == 80)
        #expect(widths.reduce(0, +) <= 600)
        #expect(widths[2] > widths[1])
        #expect(MarkdownTableLayout.fit([80, 100], into: 600, minimum: 56) == [80, 100])
    }
}

@Suite
struct EditorTableFormattingTests {
    @Test
    func repaddingAlignsColumnsAndWritesTheAlignment() throws {
        let model = try #require(MarkdownTableModel("| Name | Qty |\n|:-|-:|\n| apple | 3 |\n| kiwi | 12 |"))
        #expect(model.formatted().text == "| Name  | Qty |\n| :---- | --: |\n| apple |   3 |\n| kiwi  |  12 |")
    }

    @Test
    func centeredColumnsAreCenteredInTheSource() throws {
        let model = try #require(MarkdownTableModel("|a|\n|:-:|\n|long cell|"))
        #expect(model.formatted().text == "|     a     |\n| :-------: |\n| long cell |")
    }

    @Test
    func raggedRowsArePaddedWithoutLosingExtraCells() throws {
        let model = try #require(MarkdownTableModel("| a | b |\n|---|---|\n| 1 |\n| 1 | 2 | 3 |"))
        #expect(model.formatted().text == "| a   | b   |\n| --- | --- |\n| 1   |     |\n| 1   | 2   | 3 |")
    }

    @Test
    func wideCharactersAndEscapedPipesSurviveRepadding() throws {
        let wide = try #require(MarkdownTableModel("| \u{540D}\u{524D} | x |\n|---|---|\n| ab | y |"))
        #expect(wide.formatted().text == "| \u{540D}\u{524D} | x   |\n| ---- | --- |\n| ab   | y   |")
        let escaped = try #require(MarkdownTableModel("| a \\| b | c |\n|---|---|"))
        #expect(escaped.formatted().text == "| a \\| b | c   |\n| ------ | --- |")
    }

    @Test
    func indentedTablesKeepTheirIndent() throws {
        let model = try #require(MarkdownTableModel("  | a |\n  |---|"))
        #expect(model.formatted().text == "  | a   |\n  | --- |")
    }

    @Test
    func formattedTablesStillParseAsTables() throws {
        let model = try #require(MarkdownTableModel("| Name | Qty |\n|:-|-:|\n| `a|b` | 3 |"))
        let text = model.formatted().text
        #expect(MarkdownStructure(text).contexts == [.tableHeader, .tableDelimiter, .tableRow])
        #expect(MarkdownTableModel(text) == model)
    }
}

@Suite
struct EditorTableEditingTests {
    private func perform(_ command: MarkdownTableCommand, _ text: String, caret: Int, length: Int = 0) -> (String, NSRange)? {
        let structure = MarkdownStructure(text)
        guard let block = MarkdownTableEditing.blockRange(in: structure, line: structure.lineIndex(containing: caret)),
            let edit = MarkdownTableEditing.perform(
                command,
                in: text as NSString,
                block: block,
                selection: NSRange(location: caret, length: length)
            )
        else { return nil }
        return (edit.applied(to: text), edit.selection)
    }

    private let small = "|a|b|\n|-|-|\n|1|2|"
    private let padded = "| a   | b   |\n| --- | --- |\n| 1   | 2   |"

    @Test
    func tabRepadsAndSelectsTheNextCell() {
        let result = perform(.nextCell, small, caret: 2)
        #expect(result?.0 == padded)
        #expect(result?.1 == NSRange(location: 8, length: 1))
        let wrapped = perform(.nextCell, small, caret: 4)
        #expect(wrapped?.1 == NSRange(location: 30, length: 1))
    }

    @Test
    func tabInTheLastCellAddsARow() {
        let result = perform(.nextCell, small, caret: 15)
        #expect(result?.0 == padded + "\n|     |     |")
        #expect(result?.1 == NSRange(location: 44, length: 0))
    }

    @Test
    func shiftTabMovesBackwardsAndStopsAtTheFirstCell() {
        #expect(perform(.previousCell, small, caret: 13)?.1 == NSRange(location: 8, length: 1))
        #expect(perform(.previousCell, small, caret: 1)?.1 == NSRange(location: 2, length: 1))
    }

    @Test
    func returnAddsARowBelowTheCurrentOne() {
        let fromBody = perform(.newRow, small, caret: 13)
        #expect(fromBody?.0 == padded + "\n|     |     |")
        #expect(fromBody?.1 == NSRange(location: 44, length: 0))
        let fromHeader = perform(.newRow, small, caret: 2)
        #expect(fromHeader?.0 == "| a   | b   |\n| --- | --- |\n|     |     |\n| 1   | 2   |")
        #expect(fromHeader?.1 == NSRange(location: 30, length: 0))
    }

    @Test
    func returnOnAnEmptyLastRowLeavesTheTable() {
        let alone = perform(.newRow, "| a | b |\n| - | - |\n|   |   |", caret: 22)
        #expect(alone?.0 == "| a   | b   |\n| --- | --- |\n\n")
        #expect(alone?.1 == NSRange(location: 29, length: 0))
        let followed = perform(.newRow, "| a |\n| - |\n|   |\n\nNext", caret: 15)
        #expect(followed?.0 == "| a   |\n| --- |\n\n\n\nNext")
        #expect(followed?.1 == NSRange(location: 17, length: 0))
        let structure = MarkdownStructure(followed?.0 ?? "")
        #expect(structure.contexts == [.tableHeader, .tableDelimiter, .text, .text, .text, .text])
    }

    @Test
    func columnsAndRowsCanBeAddedAndRemoved() {
        let added = perform(.addColumn, small, caret: 2)
        #expect(added?.0 == "| a   |     | b   |\n| --- | --- | --- |\n| 1   |     | 2   |")
        #expect(added?.1 == NSRange(location: 8, length: 0))
        let removedColumn = perform(.deleteColumn, small, caret: 4)
        #expect(removedColumn?.0 == "| a   |\n| --- |\n| 1   |")
        #expect(removedColumn?.1 == NSRange(location: 2, length: 0))
        let removedRow = perform(.deleteRow, small, caret: 13)
        #expect(removedRow?.0 == "| a   | b   |\n| --- | --- |")
        #expect(perform(.deleteRow, small, caret: 2) == nil)
        #expect(perform(.deleteColumn, "|a|\n|-|", caret: 1) == nil)
        let row = perform(.addRow, small, caret: 13)
        #expect(row?.0 == padded + "\n|     |     |")
    }

    @Test
    func editsOnlyReplaceTheChangedPart() {
        let structure = MarkdownStructure(padded)
        let block = MarkdownTableEditing.blockRange(in: structure, line: 0)
        let edit = block.flatMap {
            MarkdownTableEditing.perform(.nextCell, in: padded as NSString, block: $0, selection: NSRange(location: 2, length: 0))
        }
        #expect(edit?.range.length == 0)
        #expect(edit?.replacement == "")
        #expect(edit?.selection == NSRange(location: 8, length: 1))
    }

    @Test
    func insertTableKeepsBlankLinesAroundIt() {
        let table = "|     |     |\n| --- | --- |\n|     |     |"
        let afterText = MarkdownTableEditing.insertTable(in: "Intro" as NSString, selection: NSRange(location: 5, length: 0))
        #expect(afterText.applied(to: "Intro") == "Intro\n\n" + table)
        #expect(afterText.selection == NSRange(location: 9, length: 0))
        let empty = MarkdownTableEditing.insertTable(in: "" as NSString, selection: NSRange(location: 0, length: 0))
        #expect(empty.applied(to: "") == table)
        #expect(empty.selection == NSRange(location: 2, length: 0))
        let between = MarkdownTableEditing.insertTable(in: "a\n\nb" as NSString, selection: NSRange(location: 2, length: 0))
        let result = between.applied(to: "a\n\nb")
        #expect(result == "a\n\n" + table + "\n\nb")
        #expect(MarkdownStructure(result).contexts == [.text, .text, .tableHeader, .tableDelimiter, .tableRow, .text, .text])
    }
}

@MainActor
@Suite
struct EditorTableControllerTests {
    func makeController(_ text: String) -> MarkdownEditorController {
        let controller = MarkdownEditorController()
        controller.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 100)
        controller.setText(text)
        return controller
    }

    @Test
    func tableRendersAwayFromTheCaretAndShowsAlignedSourceOnIt() throws {
        let controller = makeController("Intro\n\n| a | **b** |\n| - | -: |\n| 1 | 2 |\n\nOutro")
        controller.textView.setSelectedRange(NSRange(location: 0, length: 0))
        let header = controller.structure.fullRange(ofLine: 2)
        let rendered = try #require(controller.paragraph(for: header)?.attributedString)
        let decoration = rendered.attribute(.markdownTableRow, at: 0, effectiveRange: nil) as? MarkdownTableRowDecoration
        #expect(decoration?.row == 0)
        #expect(decoration?.layout.columnWidths.count == 2)
        #expect((decoration?.layout.rowHeights.first ?? 0) >= MarkdownTheme.shared.tableCellLineHeight)
        let delimiter = try #require(controller.paragraph(for: controller.structure.fullRange(ofLine: 3))?.attributedString)
        let collapsed = delimiter.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect((collapsed?.maximumLineHeight ?? 99) < 1)

        controller.textView.setSelectedRange(NSRange(location: header.location + 3, length: 0))
        let raw = try #require(controller.paragraph(for: header)?.attributedString)
        #expect(raw.attribute(.markdownTableRow, at: 0, effectiveRange: nil) == nil)
        #expect((raw.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
        let body = try #require(controller.paragraph(for: controller.structure.fullRange(ofLine: 4))?.attributedString)
        #expect(body.attribute(.markdownTableRow, at: 0, effectiveRange: nil) == nil)
    }

    @Test
    func tabInATableRepadsAndUndoRestoresTheSource() throws {
        let original = "|a|b|\n|-|-|\n|1|2|"
        let controller = makeController(original)
        let textView = controller.textView
        let undo = try #require(textView.undoManager)
        undo.groupsByEvent = false
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        undo.beginUndoGrouping()
        textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        undo.endUndoGrouping()
        controller.performDeferredWork()
        let padded = "| a   | b   |\n| --- | --- |\n| 1   | 2   |"
        #expect(textView.string == padded)
        #expect(controller.currentText == padded)
        #expect(textView.selectedRange() == NSRange(location: 8, length: 1))

        undo.beginUndoGrouping()
        textView.setSelectedRange(NSRange(location: 40, length: 0))
        textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        undo.endUndoGrouping()
        controller.performDeferredWork()
        #expect(textView.string == padded + "\n|     |     |")

        undo.undo()
        #expect(textView.string == padded)
        undo.undo()
        #expect(textView.string == original)
        undo.redo()
        undo.redo()
        #expect(textView.string == padded + "\n|     |     |")
    }

    @Test
    func tableCommandsWorkThroughTheResponderActions() {
        let controller = makeController("text")
        controller.textView.setSelectedRange(NSRange(location: 4, length: 0))
        controller.textView.insertMarkdownTable(nil)
        controller.performDeferredWork()
        #expect(controller.textView.string == "text\n\n|     |     |\n| --- | --- |\n|     |     |")
        #expect(controller.isSelectionInTable)
        controller.textView.insertText("x", replacementRange: controller.textView.selectedRange())
        controller.textView.addMarkdownTableColumn(nil)
        controller.performDeferredWork()
        #expect(controller.textView.string == "text\n\n| x   |     |     |\n| --- | --- | --- |\n|     |     |     |")
        controller.textView.deleteMarkdownTableColumn(nil)
        controller.textView.addMarkdownTableRow(nil)
        controller.performDeferredWork()
        #expect(controller.textView.string == "text\n\n| x   |     |\n| --- | --- |\n|     |     |\n|     |     |")
    }
}
