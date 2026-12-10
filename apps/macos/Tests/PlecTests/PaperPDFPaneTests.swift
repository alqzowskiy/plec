import AppKit
import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct PaperPDFPaneTests {
    private func key(_ character: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: character,
                charactersIgnoringModifiers: character,
                isARepeat: false,
                keyCode: 0
            )
        )
    }

    @Test
    func thePaneShowsWhatThePaperHas() {
        let halfway = PDFDownloadProgress(received: 5, total: 10)
        #expect(PDFSlot.resolve(attachment: "Attachments/a.pdf", arxivID: "1706.03762", download: nil) == .reader("Attachments/a.pdf"))
        #expect(PDFSlot.resolve(attachment: "", arxivID: "1706.03762", download: nil) == .offerDownload)
        #expect(PDFSlot.resolve(attachment: "  ", arxivID: " ", download: nil) == .offerAttach)
        #expect(PDFSlot.resolve(attachment: "", arxivID: "1706.03762", download: .downloading(halfway)) == .downloading(halfway))
        #expect(PDFSlot.resolve(attachment: "Attachments/gone.pdf", arxivID: "1706.03762", download: .waiting) == .waiting)
        #expect(PDFSlot.resolve(attachment: "", arxivID: "1706.03762", download: .failed("offline")) == .failed("offline"))
        #expect(
            PDFSlot.resolve(attachment: "Attachments/mine.pdf", arxivID: "1706.03762", download: .failed("offline"))
                == .reader("Attachments/mine.pdf")
        )
    }

    @Test
    func theSplitKeepsBothSidesReadable() {
        #expect(PaperSplitLayout.trailingWidth(total: 1001, fraction: PaperSplitLayout.defaultFraction) == 560)
        #expect(PaperSplitLayout.trailingWidth(total: 1001, fraction: 0.95) == 700)
        #expect(PaperSplitLayout.trailingWidth(total: 1001, fraction: 0.05) == 320)
        #expect(PaperSplitLayout.trailingWidth(total: 1001, fraction: .nan) == 560)
        #expect(PaperSplitLayout.trailingWidth(total: 501, fraction: 0.9) == 258)
        #expect(PaperSplitLayout.fraction(total: 1001, trailingWidth: 2000) == 0.7)
        #expect(PaperSplitLayout.fraction(total: 1001, trailingWidth: 400) == 0.4)
    }

    @Test
    func onlyPDFFilesAreTakenFromADrop() {
        let pdf = URL(fileURLWithPath: "/tmp/Attention.PDF")
        let text = URL(fileURLWithPath: "/tmp/notes.txt")
        let remote = URL(string: "https://arxiv.org/pdf/1706.03762.pdf")
        #expect(PDFFiles.isPDF(pdf))
        #expect(!PDFFiles.isPDF(text))
        #expect(remote.map(PDFFiles.isPDF) == false)
        #expect(PDFFiles.firstPDF(in: [text, pdf]) == pdf)
        #expect(PDFFiles.firstPDF(in: [text]) == nil)
    }

    @Test
    func downloadedSizeIsShownAgainstTheWhole() {
        let size = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        #expect(PDFFiles.sizeText(.starting).isEmpty)
        #expect(PDFFiles.sizeText(PDFDownloadProgress(received: 1_200_000, total: nil)) == size(1_200_000))
        #expect(
            PDFFiles.sizeText(PDFDownloadProgress(received: 1_200_000, total: 3_400_000))
                == ReaderStrings.Pane.received(size(1_200_000), of: size(3_400_000))
        )
        #expect(PDFDownloadProgress(received: 7, total: nil).fraction == nil)
        #expect(PDFDownloadProgress(received: 9, total: 3).fraction == 1)
    }

    @Test
    func anEmbeddedReaderLeavesFocusAndWindowShortcutsToTheMainWindow() async throws {
        let vault = try await ReaderTestVault.make(pdf: "Attachments/paper.pdf")
        let defaults = try ReaderTestDefaults.make()
        defer {
            ReaderTestDefaults.forget(objectID: vault.paperID, in: defaults)
            vault.remove()
        }
        let url = vault.attachmentURL("Attachments/paper.pdf")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ReaderTestPDF.write(ReaderTestPDF.textDocumentData(), to: url)
        let embedded = ReaderModel(
            objectID: vault.paperID,
            client: vault.client,
            defaults: defaults,
            router: ReaderNoteRouter(),
            presentation: .embedded
        )
        await embedded.load()
        #expect(embedded.phase == .ready)
        #expect(!embedded.pdfView.takesFocusWhenShown)
        #expect(embedded.pdfView.handlesKeysOnlyWhenFocused)

        let sidebar = embedded.isSidebarVisible
        #expect(try !embedded.handleKey(key("s", [.command, .option])))
        #expect(embedded.isSidebarVisible == sidebar)
        #expect(try !embedded.handleKey(key("\u{7F}", [.command])))
        #expect(try embedded.handleKey(key("f", [.command])))
        #expect(embedded.isFindVisible)
        embedded.stop()

        let windowed = ReaderModel(objectID: vault.paperID, client: vault.client, defaults: defaults, router: ReaderNoteRouter())
        await windowed.load()
        #expect(windowed.pdfView.takesFocusWhenShown)
        #expect(!windowed.pdfView.handlesKeysOnlyWhenFocused)
        let before = windowed.isSidebarVisible
        #expect(try windowed.handleKey(key("s", [.command, .option])))
        #expect(windowed.isSidebarVisible != before)
        windowed.isSidebarVisible = before
        windowed.stop()
    }
}
