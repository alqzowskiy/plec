import AppKit
import Foundation
import PDFKit
import Testing

@testable import Plura

@Suite
struct ReaderHighlightTests {
    private let phrase = "Different users tend to produce less semantically distinct ideas with ChatGPT"

    private func sampleDocument() throws -> PDFDocument {
        try #require(PDFDocument(data: ReaderTestPDF.textDocumentData()))
    }

    private func save(_ document: PDFDocument, to url: URL) throws {
        let data = try #require(document.dataRepresentation())
        try PDFFileSaver.save(data, to: url, expectedPageCount: document.pageCount)
    }

    @Test
    func highlightIsWrittenIntoTheFileAndReadBack() throws {
        let folder = try ReaderTestFolder()
        defer {
            folder.remove()
        }
        let url = folder.file("paper.pdf")
        try ReaderTestPDF.write(ReaderTestPDF.textDocumentData(), to: url)

        let document = try #require(PDFDocument(url: url))
        let selection = try #require(ReaderTestPDF.selection(of: phrase, in: document))
        #expect(selection.selectionsByLine().count >= 2)
        let placed = PDFHighlights.make(from: selection, color: .green, in: document)
        #expect(placed.count == 1)
        for item in placed {
            item.page.addAnnotation(item.annotation)
        }
        try save(document, to: url)

        let reopened = try #require(PDFDocument(url: url))
        let page = try #require(reopened.page(at: 0))
        let highlights = page.annotations.filter(PDFHighlights.isHighlight)
        #expect(highlights.count == 1)
        let annotation = try #require(highlights.first)
        #expect(annotation.type == "Highlight")
        #expect(HighlightColor.nearest(to: annotation.color) == .green)
        #expect(PDFHighlights.quadRects(of: annotation).count == selection.selectionsByLine().count)
        #expect(PDFHighlights.text(of: annotation, on: page) == QuoteFormatter.normalized(phrase))

        let listed = PDFHighlights.all(in: reopened)
        #expect(listed.count == 1)
        #expect(listed.first?.pageIndex == 0)
        #expect(listed.first?.text == QuoteFormatter.normalized(phrase))
    }

    @Test
    func everyColorSurvivesTheRoundTrip() throws {
        let folder = try ReaderTestFolder()
        defer {
            folder.remove()
        }
        let url = folder.file("colors.pdf")
        try ReaderTestPDF.write(ReaderTestPDF.textDocumentData(), to: url)
        let document = try #require(PDFDocument(url: url))
        let phrases = ["Creativity support tools", "Participants wrote ideas", "The assisted group", "Individual fluency"]
        for (color, phrase) in zip(HighlightColor.allCases, phrases) {
            let selection = try #require(ReaderTestPDF.selection(of: phrase, in: document))
            for item in PDFHighlights.make(from: selection, color: color, in: document) {
                item.page.addAnnotation(item.annotation)
            }
        }
        try save(document, to: url)

        let reopened = try #require(PDFDocument(url: url))
        let listed = PDFHighlights.all(in: reopened)
        #expect(listed.map(\.pageIndex) == [0, 1, 2, 2])
        #expect(listed.map { HighlightColor.nearest(to: $0.color) } == HighlightColor.allCases)
        #expect(listed.map(\.text) == phrases)
    }

    @Test
    func clickingInsideALineFindsTheHighlightButTheGapDoesNot() throws {
        let document = try sampleDocument()
        let selection = try #require(ReaderTestPDF.selection(of: phrase, in: document))
        let placed = try #require(PDFHighlights.make(from: selection, color: .yellow, in: document).first)
        placed.page.addAnnotation(placed.annotation)
        let rects = PDFHighlights.quadRects(of: placed.annotation)
        let firstLine = try #require(rects.first)
        let lastLine = try #require(rects.last)
        #expect(
            PDFHighlights.highlight(at: CGPoint(x: firstLine.midX, y: firstLine.midY), on: placed.page)
                === placed.annotation
        )
        #expect(
            PDFHighlights.highlight(at: CGPoint(x: lastLine.midX, y: lastLine.midY), on: placed.page)
                === placed.annotation
        )
        let bounds = placed.annotation.bounds
        let gap =
            firstLine.minX > bounds.minX + 8
            ? CGPoint(x: bounds.minX + 3, y: firstLine.midY)
            : CGPoint(x: lastLine.maxX + 5, y: lastLine.midY)
        #expect(bounds.contains(gap))
        #expect(PDFHighlights.highlight(at: gap, on: placed.page) == nil)
        #expect(PDFHighlights.highlight(at: CGPoint(x: bounds.midX, y: bounds.maxY + 20), on: placed.page) == nil)
    }

    @Test
    func removingAndRecoloringAreSavedToo() throws {
        let folder = try ReaderTestFolder()
        defer {
            folder.remove()
        }
        let url = folder.file("edit.pdf")
        try ReaderTestPDF.write(ReaderTestPDF.textDocumentData(), to: url)
        let document = try #require(PDFDocument(url: url))
        for phrase in ["Creativity support tools", "Participants wrote ideas"] {
            let selection = try #require(ReaderTestPDF.selection(of: phrase, in: document))
            for item in PDFHighlights.make(from: selection, color: .yellow, in: document) {
                item.page.addAnnotation(item.annotation)
            }
        }
        try save(document, to: url)

        let second = try #require(PDFDocument(url: url))
        let listed = PDFHighlights.all(in: second)
        #expect(listed.count == 2)
        let first = try #require(listed.first)
        let last = try #require(listed.last)
        first.annotation.page?.removeAnnotation(first.annotation)
        last.annotation.color = HighlightColor.pink.nsColor
        try save(second, to: url)

        let third = try #require(PDFDocument(url: url))
        let remaining = PDFHighlights.all(in: third)
        #expect(remaining.count == 1)
        #expect(remaining.first?.pageIndex == 1)
        #expect(HighlightColor.nearest(to: remaining.first?.color) == .pink)
    }

    @Test
    func scannedPagesHaveNoTextLayer() throws {
        let scanned = try #require(PDFDocument(data: ReaderTestPDF.scannedDocumentData()))
        #expect(!ReaderModel.hasTextLayer(scanned))
        #expect(ReaderModel.hasTextLayer(try sampleDocument()))
    }

    @Test
    func unknownColorsAreNotForcedIntoThePalette() {
        #expect(HighlightColor.nearest(to: NSColor(deviceRed: 0.2, green: 0.1, blue: 0.5, alpha: 1)) == nil)
        #expect(HighlightColor.nearest(to: nil) == nil)
        for color in HighlightColor.allCases {
            #expect(HighlightColor.nearest(to: color.nsColor) == color)
        }
    }
}
