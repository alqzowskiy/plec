import AppKit
import Foundation
import PDFKit
import PluraCore
import SwiftUI
import Testing

@testable import Plura

@Suite(.serialized)
struct ReaderSnapshotTests {
    private static let attachment = "Attachments/homogenization.pdf"
    private static let windowSize = CGSize(width: 1180, height: 820)

    private func preparedVault(writing data: Data?) async throws -> ReaderTestVault {
        let vault = try await ReaderTestVault.make(
            body: "## Key result\n\nIdeas become more similar across users.\n",
            pdf: Self.attachment
        )
        if let data {
            let url = vault.attachmentURL(Self.attachment)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try ReaderTestPDF.write(data, to: url)
        }
        return vault
    }

    private func reader(for vault: ReaderTestVault, defaults: UserDefaults) async -> ReaderModel {
        let reader = ReaderModel(objectID: vault.paperID, client: vault.client, defaults: defaults, router: ReaderNoteRouter())
        await reader.load()
        return reader
    }

    private func expectConcealedOnSecondScreen(_ snapshot: SnapshotWindow) {
        let screens = NSScreen.screens
        if screens.count > 1 {
            #expect(screens[1].frame.contains(snapshot.window.frame), "window left the second display")
        }
        #expect(snapshot.window.alphaValue == 0)
        let shown = NSApp.windows.filter { $0.isVisible && $0.level == .normal && $0.alphaValue > 0 }
        #expect(shown.isEmpty, "visible windows: \(shown.map(\.title))")
    }

    private func writeWithPages(_ window: SnapshotWindow, reader: ReaderModel, named name: String) throws {
        let bitmap = try #require(window.image())
        let frameView = try #require(window.window.contentView?.superview)
        let pdfView = reader.pdfView
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let cg = context.cgContext
        func flipped(_ rect: CGRect) -> CGRect {
            frameView.isFlipped
                ? CGRect(x: rect.minX, y: frameView.bounds.height - rect.maxY, width: rect.width, height: rect.height)
                : rect
        }
        let visible = flipped(pdfView.convert(pdfView.bounds, to: frameView))
        cg.saveGState()
        cg.clip(to: visible)
        for page in pdfView.visiblePages {
            let box = page.bounds(for: pdfView.displayBox)
            let onScreen = flipped(pdfView.convert(pdfView.convert(box, from: page), to: frameView))
            cg.saveGState()
            cg.translateBy(x: onScreen.minX, y: onScreen.minY)
            cg.scaleBy(x: onScreen.width / box.width, y: onScreen.height / box.height)
            cg.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: pdfView.displayBox, to: cg)
            cg.restoreGState()
        }
        cg.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: SnapshotStore.folder, withIntermediateDirectories: true)
        try data.write(to: SnapshotStore.folder.appending(path: "\(name).png"))
    }

    private func select(_ phrase: String, in reader: ReaderModel) async throws {
        let document = try #require(reader.document)
        let selection = try #require(ReaderTestPDF.selection(of: phrase, in: document))
        reader.pdfView.setCurrentSelection(selection, animate: false)
        try? await Task.sleep(for: .milliseconds(80))
    }

    @Test
    func readerHighlightsAndQuotesThroughTheWindow() async throws {
        let vault = try await preparedVault(writing: ReaderTestPDF.textDocumentData())
        let defaults = try ReaderTestDefaults.make()
        defer {
            ReaderTestDefaults.forget(objectID: vault.paperID, in: defaults)
            vault.remove()
        }
        let reader = await reader(for: vault, defaults: defaults)
        #expect(reader.phase == .ready)
        #expect(reader.banner == nil)
        reader.isSidebarVisible = true
        reader.sidebarMode = .highlights
        reader.highlightColor = .yellow

        let window = SnapshotWindow(size: Self.windowSize, appearance: .aqua, content: ReaderView(reader: reader))
        await window.settle()

        try await select("Different users tend to produce less semantically distinct ideas with ChatGPT", in: reader)
        #expect(reader.canHighlightSelection)
        reader.highlightSelection()
        await reader.pendingSave?.value

        reader.highlightColor = .green
        try await select("one minus the cosine similarity of their embeddings", in: reader)
        reader.highlightSelection()
        await reader.pendingSave?.value

        reader.highlightColor = .pink
        try await select("narrows the space of ideas", in: reader)
        reader.highlightSelection()
        await reader.pendingSave?.value
        #expect(reader.highlights.count == 3)

        try await select("Creativity support tools have a long history", in: reader)
        #expect(reader.canQuoteSelection)
        await reader.addSelectionToNote()
        let first = try #require(reader.highlights.first)
        await reader.addToNote(first)

        await window.settle(.milliseconds(500))
        expectConcealedOnSecondScreen(window)
        let bitmap = try #require(window.image())
        #expect(bitmap.pixelsWide >= Int(Self.windowSize.width))
        try writeWithPages(window, reader: reader, named: "reader-light")
        window.close()
        reader.stop()

        let saved = try #require(PDFDocument(url: vault.attachmentURL(Self.attachment)))
        let onDisk = PDFHighlights.all(in: saved)
        #expect(onDisk.count == 3)
        #expect(Set(onDisk.compactMap { HighlightColor.nearest(to: $0.color) }) == [.yellow, .green, .pink])

        let body = try await vault.body()
        #expect(
            body.hasSuffix(
                "\n\n> Creativity support tools have a long history\n\n(p. 1)\n\n> Different users tend to produce less semantically distinct ideas with ChatGPT\n\n(p. 1)\n"
            )
        )
        #expect(body.hasPrefix("## Key result\n\nIdeas become more similar across users.\n\n> "))

        let reopened = ReaderModel(
            objectID: vault.paperID,
            client: vault.client,
            defaults: defaults,
            router: ReaderNoteRouter()
        )
        #expect(reopened.phase == .loading)
        #expect(reopened.isSidebarVisible)
        #expect(reopened.sidebarMode == .highlights)
        let dark = SnapshotWindow(size: Self.windowSize, appearance: .darkAqua, content: ReaderView(reader: reopened))
        await dark.settle()
        #expect(reopened.phase == .ready)
        #expect(reopened.highlights.count == 3)
        try await select("Participants wrote ideas", in: reopened)
        #expect(reopened.canHighlightSelection)
        reopened.pdfView.clearSelection()
        reopened.isFindVisible = true
        reopened.findQuery = "ideas"
        reopened.runFind()
        #expect(reopened.matches.count >= 4)
        #expect(reopened.findStatus == ReaderStrings.Find.position((reopened.matchIndex ?? 0) + 1, of: reopened.matches.count))
        await dark.settle(.milliseconds(600))
        expectConcealedOnSecondScreen(dark)
        try writeWithPages(dark, reader: reopened, named: "reader-dark")
        dark.close()
        reopened.stop()
    }

    @Test
    func failureStatesRender() async throws {
        let defaults = try ReaderTestDefaults.make()
        let size = CGSize(width: 760, height: 560)

        let missing = try await preparedVault(writing: nil)
        let missingReader = await reader(for: missing, defaults: defaults)
        #expect(missingReader.phase == .missing(path: Self.attachment))

        let notPDF = try await preparedVault(writing: Data("<html>Too many requests</html>".utf8))
        let notPDFReader = await reader(for: notPDF, defaults: defaults)
        #expect(notPDFReader.phase == .notPDF(name: "homogenization.pdf"))

        let locked = try await preparedVault(writing: nil)
        let lockedURL = locked.attachmentURL(Self.attachment)
        try FileManager.default.createDirectory(at: lockedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ReaderTestPDF.writeLocked(to: lockedURL, password: "plura")
        let lockedReader = await reader(for: locked, defaults: defaults)
        #expect(lockedReader.phase == .locked)

        let scanned = try await preparedVault(writing: ReaderTestPDF.scannedDocumentData())
        let scannedReader = await reader(for: scanned, defaults: defaults)
        #expect(scannedReader.phase == .ready)
        #expect(!scannedReader.hasTextLayer)
        #expect(scannedReader.banner == ReaderStrings.Banners.noTextLayer)

        let noFile = try await ReaderTestVault.make()
        let noFileReader = await reader(for: noFile, defaults: defaults)
        #expect(noFileReader.phase == .noFile)

        defer {
            for vault in [missing, notPDF, locked, scanned, noFile] {
                ReaderTestDefaults.forget(objectID: vault.paperID, in: defaults)
                vault.remove()
            }
        }

        let states: [(String, ReaderModel, NSAppearance.Name)] = [
            ("reader-missing-light", missingReader, .aqua),
            ("reader-not-pdf-dark", notPDFReader, .darkAqua),
            ("reader-locked-light", lockedReader, .aqua),
            ("reader-scan-light", scannedReader, .aqua),
            ("reader-no-file-dark", noFileReader, .darkAqua),
        ]
        for (name, reader, appearance) in states {
            let window = SnapshotWindow(size: size, appearance: appearance, content: ReaderView(reader: reader))
            await window.settle(.milliseconds(700))
            expectConcealedOnSecondScreen(window)
            if reader.phase == .ready {
                try writeWithPages(window, reader: reader, named: name)
            } else {
                window.write(named: name)
            }
            window.close()
            reader.stop()
        }

        lockedReader.unlock(with: "wrong")
        #expect(lockedReader.passwordFailed)
        #expect(lockedReader.phase == .locked)
        lockedReader.unlock(with: "plura")
        #expect(lockedReader.phase == .ready)
        #expect(!lockedReader.canAnnotate)
        #expect(lockedReader.banner == ReaderStrings.Banners.readOnly)
    }

    private func pdfViews(in view: NSView?) -> [ReaderPDFView] {
        guard let view else {
            return []
        }
        return (view as? ReaderPDFView).map { [$0] } ?? view.subviews.flatMap { pdfViews(in: $0) }
    }

    @Test
    func windowRootOpensOnlyPapersOfTheOpenSpace() async throws {
        let vault = try await SampleVault.make()
        let defaults = try ReaderTestDefaults.make()
        defer {
            ReaderTestDefaults.forget(objectID: vault.paperID, in: defaults)
            vault.remove()
        }
        let client = try #require(vault.model.client)
        let url = URL(fileURLWithPath: client.workspace.absolutePath(relative: Self.attachment))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ReaderTestPDF.write(ReaderTestPDF.textDocumentData(), to: url)
        let paperID = vault.paperID
        let current = try await client.perform { try $0.getObject(id: paperID) }
        let patch = ObjectPatch(
            title: nil,
            changedFields: [Field(name: "pdf", value: .text(value: Self.attachment))],
            clearedFields: [],
            tags: nil,
            body: nil
        )
        _ = try await client.perform { try $0.updateObject(id: paperID, patch: patch, expectedRevision: current.revision) }

        let here = ReaderTarget(objectID: paperID, spacePath: vault.model.vaultPath)
        let window = SnapshotWindow(
            size: Self.windowSize,
            appearance: .aqua,
            content: ReaderWindowRoot(target: here, defaults: defaults).environment(vault.model)
        )
        await window.settle()
        expectConcealedOnSecondScreen(window)
        let shown = pdfViews(in: window.window.contentView)
        #expect(shown.count == 1)
        #expect(shown.first?.document?.pageCount == 3)
        window.close()

        let elsewhere = ReaderTarget(objectID: paperID, spacePath: "/another/space")
        let other = SnapshotWindow(
            size: CGSize(width: 760, height: 560),
            appearance: .aqua,
            content: ReaderWindowRoot(target: elsewhere, defaults: defaults).environment(vault.model)
        )
        await other.settle(.milliseconds(500))
        expectConcealedOnSecondScreen(other)
        #expect(pdfViews(in: other.window.contentView).isEmpty)
        other.write(named: "reader-other-space-light")
        other.close()
    }

    @Test
    func paperDetailOffersTheReader() async throws {
        let vault = try await preparedVault(writing: ReaderTestPDF.textDocumentData())
        defer {
            vault.remove()
        }
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()
        #expect(editor.attachmentURL() != nil)
        for (name, appearance) in [("reader-entry-light", NSAppearance.Name.aqua), ("reader-entry-dark", .darkAqua)] {
            let window = SnapshotWindow(
                size: CGSize(width: 680, height: 640),
                appearance: appearance,
                content: PropertyListView(editor: editor)
                    .padding(28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(AppModel())
            )
            await window.settle(.milliseconds(500))
            expectConcealedOnSecondScreen(window)
            window.write(named: name)
            window.close()
        }
    }

    @Test
    func highlightListReadsInBothAppearances() async throws {
        let vault = try await preparedVault(writing: ReaderTestPDF.textDocumentData())
        let defaults = try ReaderTestDefaults.make()
        defer {
            ReaderTestDefaults.forget(objectID: vault.paperID, in: defaults)
            vault.remove()
        }
        let url = vault.attachmentURL(Self.attachment)
        let document = try #require(PDFDocument(url: url))
        for (phrase, color) in [("narrows the space of ideas", HighlightColor.pink), ("Participants wrote ideas", .blue)] {
            let selection = try #require(ReaderTestPDF.selection(of: phrase, in: document))
            for item in PDFHighlights.make(from: selection, color: color, in: document) {
                item.page.addAnnotation(item.annotation)
            }
        }
        try PDFFileSaver.save(try #require(document.dataRepresentation()), to: url, expectedPageCount: document.pageCount)
        let reader = await reader(for: vault, defaults: defaults)
        #expect(reader.highlights.count == 2)
        for (name, appearance) in [("reader-highlights-light", NSAppearance.Name.aqua), ("reader-highlights-dark", .darkAqua)] {
            let window = SnapshotWindow(
                size: CGSize(width: 280, height: 360),
                appearance: appearance,
                content: ReaderHighlightList(reader: reader)
            )
            await window.settle(.milliseconds(500))
            expectConcealedOnSecondScreen(window)
            window.write(named: name)
            window.close()
        }
        reader.stop()
    }
}
