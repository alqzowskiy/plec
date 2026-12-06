import Foundation
import Testing

@testable import Plura

@Suite
struct EditorListContinuationTests {
    private func continued(_ text: String, caret: Int, context: MarkdownLineContext = .text) -> (String, Int)? {
        guard let edit = MarkdownEditing.continueBlock(in: text as NSString, selection: NSRange(location: caret, length: 0), context: context)
        else { return nil }
        return (edit.applied(to: text), edit.selection.location)
    }

    @Test
    func returnContinuesBulletNumberedAndTaskItems() {
        #expect(continued("- item", caret: 6).map(\.0) == "- item\n- ")
        #expect(continued("- item", caret: 6).map(\.1) == 9)
        #expect(continued("* item", caret: 6).map(\.0) == "* item\n* ")
        #expect(continued("3. third", caret: 8).map(\.0) == "3. third\n4. ")
        #expect(continued("9) ninth", caret: 8).map(\.0) == "9) ninth\n10) ")
        #expect(continued("- [x] done", caret: 10).map(\.0) == "- [x] done\n- [ ] ")
        #expect(continued("\t- nested", caret: 9).map(\.0) == "\t- nested\n\t- ")
    }

    @Test
    func returnInsideAnItemSplitsTheText() {
        #expect(continued("- abcd", caret: 4).map(\.0) == "- ab\n- cd")
    }

    @Test
    func returnOnAnEmptyItemEndsOrOutdentsTheList() {
        let ended = continued("- a\n- ", caret: 6)
        #expect(ended?.0 == "- a\n")
        #expect(ended?.1 == 4)
        let outdented = continued("- a\n\t- ", caret: 7)
        #expect(outdented?.0 == "- a\n- ")
        #expect(outdented?.1 == 6)
        #expect(continued("- [ ] ", caret: 6).map(\.0) == "")
    }

    @Test
    func returnContinuesAndEndsQuotes() {
        #expect(continued("> quoted", caret: 8).map(\.0) == "> quoted\n> ")
        #expect(continued("> ", caret: 2).map(\.0) == "")
    }

    @Test
    func returnIsLeftAloneOutsideLists() {
        #expect(continued("plain text", caret: 5) == nil)
        #expect(continued("- item", caret: 1) == nil)
        #expect(continued("- item", caret: 6, context: .codeContent) == nil)
    }
}

@Suite
struct EditorIndentationTests {
    private func indented(_ text: String, selection: NSRange, outdent: Bool) -> (String, NSRange)? {
        guard let edit = MarkdownEditing.indentLists(in: text as NSString, selection: selection, outdent: outdent) else { return nil }
        return (edit.applied(to: text), edit.selection)
    }

    @Test
    func tabIndentsTheCurrentItem() {
        let result = indented("- a\n- b", selection: NSRange(location: 5, length: 0), outdent: false)
        #expect(result?.0 == "- a\n\t- b")
        #expect(result?.1 == NSRange(location: 6, length: 0))
    }

    @Test
    func tabIndentsEverySelectedItem() {
        let result = indented("- a\n- b", selection: NSRange(location: 2, length: 5), outdent: false)
        #expect(result?.0 == "\t- a\n\t- b")
        #expect(result?.1 == NSRange(location: 3, length: 6))
    }

    @Test
    func shiftTabRemovesOneLevel() {
        #expect(indented("\t- a", selection: NSRange(location: 4, length: 0), outdent: true)?.0 == "- a")
        #expect(indented("\t- a", selection: NSRange(location: 4, length: 0), outdent: true)?.1 == NSRange(location: 3, length: 0))
        #expect(indented("    - a", selection: NSRange(location: 7, length: 0), outdent: true)?.0 == "- a")
        #expect(indented("  - a", selection: NSRange(location: 1, length: 0), outdent: true)?.1 == NSRange(location: 0, length: 0))
    }

    @Test
    func tabOutsideListsIsLeftAlone() {
        #expect(indented("plain", selection: NSRange(location: 2, length: 0), outdent: false) == nil)
    }
}

@Suite
struct EditorEmphasisTests {
    private func toggled(_ style: EmphasisStyle, _ text: String, _ selection: NSRange) -> (String, NSRange) {
        let edit = MarkdownEditing.toggleEmphasis(style, in: text as NSString, selection: selection)
        return (edit.applied(to: text), edit.selection)
    }

    @Test
    func boldWrapsAndUnwrapsTheSelection() {
        let wrapped = toggled(.strong, "a word b", NSRange(location: 2, length: 4))
        #expect(wrapped.0 == "a **word** b")
        #expect(wrapped.1 == NSRange(location: 4, length: 4))
        let unwrapped = toggled(.strong, wrapped.0, wrapped.1)
        #expect(unwrapped.0 == "a word b")
        #expect(unwrapped.1 == NSRange(location: 2, length: 4))
    }

    @Test
    func italicUsesASingleAsterisk() {
        #expect(toggled(.emphasis, "a word b", NSRange(location: 2, length: 4)).0 == "a *word* b")
        #expect(toggled(.emphasis, "a *word* b", NSRange(location: 3, length: 4)).0 == "a word b")
    }

    @Test
    func caretInsideEmphasisRemovesIt() {
        let result = toggled(.strong, "a **word** b", NSRange(location: 6, length: 0))
        #expect(result.0 == "a word b")
        #expect(result.1 == NSRange(location: 4, length: 0))
    }

    @Test
    func emptyCaretInsertsAndRemovesAPair() {
        let inserted = toggled(.strong, "ab", NSRange(location: 1, length: 0))
        #expect(inserted.0 == "a****b")
        #expect(inserted.1 == NSRange(location: 3, length: 0))
        let removed = toggled(.strong, inserted.0, inserted.1)
        #expect(removed.0 == "ab")
        #expect(removed.1 == NSRange(location: 1, length: 0))
    }

    @Test
    func checkboxTogglesBetweenOpenAndDone() {
        let open = "- [ ] task"
        let edit = MarkdownEditing.toggleTask(in: open as NSString, lineLocation: 0, selection: NSRange(location: 8, length: 0))
        #expect(edit?.applied(to: open) == "- [x] task")
        #expect(edit?.selection == NSRange(location: 8, length: 0))
        let done = "x\n- [X] task"
        #expect(MarkdownEditing.toggleTask(in: done as NSString, lineLocation: 2, selection: NSRange())?.applied(to: done) == "x\n- [ ] task")
        #expect(MarkdownEditing.toggleTask(in: "- plain" as NSString, lineLocation: 0, selection: NSRange()) == nil)
    }
}

@Suite
struct EditorWikilinkCompletionTests {
    @Test
    func openBracketsAtCaretProduceAQuery() {
        let query = WikilinkCompletion.query(in: "see [[Ent" as NSString, caret: 9)
        #expect(query == WikilinkQuery(anchor: 4, replaceRange: NSRange(location: 4, length: 5), query: "Ent"))
        #expect(WikilinkCompletion.query(in: "see [[" as NSString, caret: 6)?.query == "")
    }

    @Test
    func closedAliasedOrCodeLinksDoNotProduceAQuery() {
        #expect(WikilinkCompletion.query(in: "see [[Ent]]" as NSString, caret: 11) == nil)
        #expect(WikilinkCompletion.query(in: "see [[Ent|al" as NSString, caret: 12) == nil)
        #expect(WikilinkCompletion.query(in: "see [[Ent#Head" as NSString, caret: 14) == nil)
        #expect(WikilinkCompletion.query(in: "`[[code`" as NSString, caret: 7) == nil)
        #expect(WikilinkCompletion.query(in: "see [[Ent" as NSString, caret: 9, context: .codeContent) == nil)
        #expect(WikilinkCompletion.query(in: "one [[\ntwo" as NSString, caret: 10) == nil)
    }

    @Test
    func acceptingReplacesTheQueryAndLeavesTheCaretAfterTheLink() {
        let text = "see [[Ent and more"
        let query = WikilinkCompletion.query(in: text as NSString, caret: 9)
        let edit = query.map { WikilinkCompletion.acceptance(of: "Concepts/Entropy", for: $0) }
        #expect(edit?.applied(to: text) == "see [[Concepts/Entropy]] and more")
        #expect(edit?.selection == NSRange(location: 24, length: 0))
    }

    @Test
    func acceptingInsideAnExistingLinkConsumesItsClosingBrackets() {
        let text = "[[Ent]] tail"
        let query = WikilinkCompletion.query(in: text as NSString, caret: 5)
        #expect(query?.replaceRange == NSRange(location: 0, length: 7))
        let edit = query.map { WikilinkCompletion.acceptance(of: "Entropy", for: $0) }
        #expect(edit?.applied(to: text) == "[[Entropy]] tail")
        #expect(edit?.selection == NSRange(location: 11, length: 0))
    }
}

@Suite
struct EditorExternalChangeTests {
    @Test
    func differenceFindsTheChangedMiddle() {
        let difference = MarkdownEditorController.difference(from: "hello world", to: "hello brave world")
        #expect(difference.removed == NSRange(location: 6, length: 0))
        #expect(difference.inserted == NSRange(location: 6, length: 6))
        let replaced = MarkdownEditorController.difference(from: "abcXdef", to: "abcYYdef")
        #expect(replaced.removed == NSRange(location: 3, length: 1))
        #expect(replaced.inserted == NSRange(location: 3, length: 2))
        let repeated = MarkdownEditorController.difference(from: "aaa", to: "aaaa")
        #expect(repeated.removed.length == 0)
        #expect(repeated.inserted.length == 1)
    }
}
