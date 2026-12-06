import Foundation
import PDFKit
import Testing

@testable import Plura

@Suite
struct ReaderSaveTests {
    private struct SimulatedFailure: Error {}

    private func highlightedData(from url: URL) throws -> (Data, Int) {
        let document = try #require(PDFDocument(data: try Data(contentsOf: url)))
        let selection = try #require(ReaderTestPDF.selection(of: "Participants wrote ideas", in: document))
        for item in PDFHighlights.make(from: selection, color: .blue, in: document) {
            item.page.addAnnotation(item.annotation)
        }
        return (try #require(document.dataRepresentation()), document.pageCount)
    }

    @Test
    func saveReplacesTheFileAndLeavesNoTemporaryFiles() throws {
        let folder = try ReaderTestFolder()
        defer {
            folder.remove()
        }
        let url = folder.file("paper.pdf")
        try ReaderTestPDF.write(ReaderTestPDF.textDocumentData(), to: url)
        let (data, pages) = try highlightedData(from: url)

        try PDFFileSaver.save(data, to: url, expectedPageCount: pages)

        #expect(folder.contents() == ["paper.pdf"])
        let reopened = try #require(PDFDocument(url: url))
        #expect(reopened.pageCount == pages)
        #expect(PDFHighlights.all(in: reopened).count == 1)
    }

    @Test
    func unreadableOutputNeverReachesTheFile() throws {
        let folder = try ReaderTestFolder()
        defer {
            folder.remove()
        }
        let url = folder.file("paper.pdf")
        let original = ReaderTestPDF.textDocumentData()
        try ReaderTestPDF.write(original, to: url)

        #expect(throws: PDFSaveError.unreadableOutput) {
            try PDFFileSaver.save(Data("not a pdf".utf8), to: url, expectedPageCount: 3)
        }
        #expect(throws: PDFSaveError.unreadableOutput) {
            try PDFFileSaver.save(original, to: url, expectedPageCount: 7)
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(folder.contents() == ["paper.pdf"])
    }

    @Test
    func failedReplaceKeepsTheOriginalAndCleansUp() throws {
        let folder = try ReaderTestFolder()
        defer {
            folder.remove()
        }
        let url = folder.file("paper.pdf")
        let original = ReaderTestPDF.textDocumentData()
        try ReaderTestPDF.write(original, to: url)
        let (data, pages) = try highlightedData(from: url)

        #expect(throws: SimulatedFailure.self) {
            try PDFFileSaver.save(data, to: url, expectedPageCount: pages) { _, replacement in
                #expect(FileManager.default.fileExists(atPath: replacement.path(percentEncoded: false)))
                #expect(replacement.deletingLastPathComponent().path == url.deletingLastPathComponent().path)
                throw SimulatedFailure()
            }
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(folder.contents() == ["paper.pdf"])
    }

    @Test
    func readOnlyFolderFailsWithoutTouchingTheFile() throws {
        let folder = try ReaderTestFolder()
        let path = folder.url.path(percentEncoded: false)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            folder.remove()
        }
        let url = folder.file("paper.pdf")
        let original = ReaderTestPDF.textDocumentData()
        try ReaderTestPDF.write(original, to: url)
        let (data, pages) = try highlightedData(from: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)

        #expect(throws: (any Error).self) {
            try PDFFileSaver.save(data, to: url, expectedPageCount: pages)
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(folder.contents() == ["paper.pdf"])
    }

    @Test
    func temporaryFileSitsBesideTheOriginalAndIsHidden() {
        let url = URL(fileURLWithPath: "/tmp/space/Attachments/1706.03762.pdf")
        let temporary = PDFFileSaver.temporaryURL(beside: url)
        #expect(temporary.deletingLastPathComponent() == url.deletingLastPathComponent())
        #expect(temporary.lastPathComponent.hasPrefix(".1706.03762.plura-"))
        #expect(temporary.pathExtension == "tmp")
    }

    @Test
    func fingerprintNoticesChangesMadeElsewhere() throws {
        let folder = try ReaderTestFolder()
        defer {
            folder.remove()
        }
        let url = folder.file("paper.pdf")
        try ReaderTestPDF.write(ReaderTestPDF.textDocumentData(), to: url)
        let before = try #require(FileFingerprint.of(url))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path(percentEncoded: false))
        #expect(FileFingerprint.of(url) != before)
        #expect(FileFingerprint.of(folder.file("missing.pdf")) == nil)
    }
}
