import Foundation
import Testing

@testable import Plura

@Suite
struct EditorBlockScannerTests {
    @Test
    func headingLevelAndMarkerAreDetected() {
        let line = MarkdownLineScanner.scan("## Results and *notes*")
        #expect(line.block == .heading(level: 2, markerRange: NSRange(location: 0, length: 3)))
        #expect(line.spans.map(\.kind) == [.emphasis])
        #expect(line.spans.first?.contentRange == NSRange(location: 16, length: 5))
    }

    @Test
    func hashWithoutSpaceIsNotAHeading() {
        #expect(MarkdownLineScanner.scan("#hashtag").block == .paragraph)
        #expect(MarkdownLineScanner.scan("####### seven").block == .paragraph)
    }

    @Test
    func bulletNumberedAndTaskItemsAreDetected() {
        guard case .listItem(let bullet) = MarkdownLineScanner.scan("- first").block else {
            Issue.record("bullet not detected")
            return
        }
        #expect(bullet.marker == .bullet)
        #expect(bullet.contentStart == 2)

        guard case .listItem(let ordered) = MarkdownLineScanner.scan("\t12. twelfth").block else {
            Issue.record("ordered item not detected")
            return
        }
        #expect(ordered.marker == .ordered(number: 12, delimiter: UTF16Unit.period))
        #expect(ordered.indentRange == NSRange(location: 0, length: 1))
        #expect(ordered.contentStart == 5)

        guard case .listItem(let task) = MarkdownLineScanner.scan("- [x] done").block else {
            Issue.record("task not detected")
            return
        }
        #expect(task.isTask)
        #expect(task.isChecked)
        #expect(task.checkboxRange == NSRange(location: 2, length: 3))
        #expect(task.contentStart == 6)
    }

    @Test
    func emphasisAtLineStartIsNotABullet() {
        #expect(MarkdownLineScanner.scan("*italic* start").block == .paragraph)
        #expect(MarkdownLineScanner.scan("**bold** start").block == .paragraph)
    }

    @Test
    func horizontalRuleWinsOverBullet() {
        #expect(MarkdownLineScanner.scan("---").block == .horizontalRule)
        #expect(MarkdownLineScanner.scan("* * *").block == .horizontalRule)
    }

    @Test
    func quoteMarkerIncludesNestedLevels() {
        #expect(MarkdownLineScanner.scan("> > nested").block == .quote(markerRange: NSRange(location: 0, length: 4)))
    }
}

@Suite
struct EditorStructureTests {
    @Test
    func fencedCodeLinesAreMarkedAndUnclosedFenceRunsToEnd() {
        let structure = MarkdownStructure("text\n```swift\nlet a = 1\n```\nafter\n~~~\nopen")
        #expect(structure.contexts == [.text, .codeFenceOpen, .codeContent, .codeFenceClose, .text, .codeFenceOpen, .codeContent])
    }

    @Test
    func displayMathNeedsAClosingLine() {
        let closed = MarkdownStructure("$$\nE = mc^2\n$$\ntext")
        #expect(closed.contexts == [.mathOpen, .mathContent, .mathClose, .text])
        let single = MarkdownStructure("$$ a^2 + b^2 $$")
        #expect(single.contexts == [.mathSingleLine])
        let unclosed = MarkdownStructure("$$\nE = mc^2\n\nmore")
        #expect(unclosed.contexts == [.text, .text, .text, .text])
        #expect(closed.mathBlockLines(around: 1) == 0...2)
    }

    @Test
    func lineLookupHandlesCarriageReturns() {
        let structure = MarkdownStructure("one\r\ntwo\nthree")
        #expect(structure.lineCount == 3)
        #expect(structure.contentRange(ofLine: 0) == NSRange(location: 0, length: 3))
        #expect(structure.lineIndex(containing: 5) == 1)
        #expect(structure.lineIndex(containing: 14) == 2)
    }

    @Test
    func updateReportsLinesWhoseContextChangedOutsideTheEdit() {
        var structure = MarkdownStructure("a\nb\nc\nd")
        let edited = "```\nb\nc\nd"
        let changed = structure.update(units: Array(edited.utf16), editedRange: NSRange(location: 0, length: 3), changeInLength: 2)
        #expect(changed == [1, 2, 3])
        #expect(structure.contexts == [.codeFenceOpen, .codeContent, .codeContent, .codeContent])
    }
}

@Suite
struct EditorInlineScannerTests {
    private func kinds(_ text: String) -> [MarkdownInlineKind] {
        MarkdownInlineScanner.scan(text).map(\.kind)
    }

    @Test
    func strongEmphasisAndStrikethrough() {
        let spans = MarkdownInlineScanner.scan("a **bold** and _it_ and ~~gone~~")
        #expect(spans.map(\.kind) == [.strong, .emphasis, .strikethrough])
        #expect(spans[0].contentRange == NSRange(location: 4, length: 4))
        #expect(spans[0].leadingMarker == NSRange(location: 2, length: 2))
        #expect(spans[1].contentRange == NSRange(location: 16, length: 2))
    }

    @Test
    func tripleDelimitersNestStrongAndEmphasis() {
        let spans = MarkdownInlineScanner.scan("***both***")
        #expect(Set(spans.map(\.kind)) == [.strong, .emphasis])
    }

    @Test
    func intrawordUnderscoreIsLiteral() {
        #expect(kinds("snake_case_name").isEmpty)
        #expect(kinds("2 * 3 * 4").isEmpty)
    }

    @Test
    func codeSpanProtectsItsContent() {
        let spans = MarkdownInlineScanner.scan("use `**not bold** [[nope]] $x$` here")
        #expect(spans.map(\.kind) == [.code])
        #expect(spans[0].contentRange == NSRange(location: 5, length: 25))
    }

    @Test
    func doubleBacktickCodeSpanAllowsSingleBacktickInside() {
        let spans = MarkdownInlineScanner.scan("``a ` b``")
        #expect(spans.map(\.kind) == [.code])
        #expect(spans[0].contentRange == NSRange(location: 2, length: 5))
    }

    @Test
    func markdownLinkKeepsDestination() {
        let spans = MarkdownInlineScanner.scan("see [the **paper**](https://arxiv.org/abs/1 \"title\") now")
        #expect(spans.map(\.kind) == [.link(destination: "https://arxiv.org/abs/1"), .strong])
        #expect(spans[0].contentRange == NSRange(location: 5, length: 13))
    }

    @Test
    func wikilinkFormsResolveTheirTarget() {
        let plain = MarkdownInlineScanner.scan("[[Entropy]]")
        #expect(plain.map(\.kind) == [.wikilink(target: "Entropy", isEmbed: false)])
        #expect(plain[0].contentRange == NSRange(location: 2, length: 7))

        let alias = MarkdownInlineScanner.scan("[[Entropy|shown text]]")
        #expect(alias.map(\.kind) == [.wikilink(target: "Entropy", isEmbed: false)])
        #expect(alias[0].contentRange == NSRange(location: 10, length: 10))

        #expect(kinds("[[Entropy#Definition]]") == [.wikilink(target: "Entropy", isEmbed: false)])
        #expect(kinds("[[Concepts/Entropy|e]]") == [.wikilink(target: "Concepts/Entropy", isEmbed: false)])
        #expect(kinds("![[Figure]]") == [.wikilink(target: "Figure", isEmbed: true)])
    }

    @Test
    func emphasisAroundWikilinkStillApplies() {
        #expect(Set(kinds("**[[Entropy]]**")) == [.strong, .wikilink(target: "Entropy", isEmbed: false)])
    }

    @Test
    func inlineMathIsDetected() {
        let spans = MarkdownInlineScanner.scan("energy $E = mc^2$ holds")
        #expect(spans.map(\.kind) == [.math(source: "E = mc^2")])
        #expect(spans[0].range == NSRange(location: 7, length: 10))
    }

    @Test
    func dollarAmountsAreNotMath() {
        #expect(kinds("It costs $5 and $10 today").isEmpty)
        #expect(kinds("Plans: $5/$10 per month").isEmpty)
        #expect(kinds("between $5.00 and $7.50.").isEmpty)
        #expect(kinds("a $ b $ c").isEmpty)
        #expect(kinds("US$5 or 5$ only").isEmpty)
    }

    @Test
    func escapedDollarAndAsteriskAreLiteral() {
        #expect(kinds("\\$x$ and \\*not\\*") == [.escape, .escape, .escape])
    }

    @Test
    func doubleDollarInsideParagraphIsNotInlineMath() {
        #expect(kinds("inline $$x$$ here").isEmpty)
    }
}
