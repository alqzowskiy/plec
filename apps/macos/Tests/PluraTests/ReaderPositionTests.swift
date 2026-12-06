import Foundation
import Testing

@testable import Plura

@Suite
struct ReaderPositionTests {
    @Test
    func lastPageIsRememberedPerPaper() throws {
        let defaults = try ReaderTestDefaults.make()
        let first = "paper-\(UUID().uuidString)"
        let second = "paper-\(UUID().uuidString)"
        defer {
            ReaderTestDefaults.forget(objectID: first, in: defaults)
            ReaderTestDefaults.forget(objectID: second, in: defaults)
        }
        let store = ReaderPositionStore(defaults: defaults)
        #expect(store.lastPage(for: first, pageCount: 20) == 0)

        store.remember(11, for: first)
        store.remember(3, for: second)

        let reopened = ReaderPositionStore(defaults: defaults)
        #expect(reopened.lastPage(for: first, pageCount: 20) == 11)
        #expect(reopened.lastPage(for: second, pageCount: 20) == 3)
        #expect(defaults.integer(forKey: ReaderPositionStore.key(for: first)) == 11)
    }

    @Test
    func rememberedPageIsClampedToTheDocument() throws {
        let defaults = try ReaderTestDefaults.make()
        let paper = "paper-\(UUID().uuidString)"
        defer {
            ReaderTestDefaults.forget(objectID: paper, in: defaults)
        }
        let store = ReaderPositionStore(defaults: defaults)
        store.remember(40, for: paper)
        #expect(store.lastPage(for: paper, pageCount: 12) == 11)
        #expect(store.lastPage(for: paper, pageCount: 0) == 0)
        store.remember(-5, for: paper)
        #expect(store.lastPage(for: paper, pageCount: 12) == 0)
    }

    @Test
    func readerOpensOnTheRememberedPageAndKeepsTrackingIt() async throws {
        let vault = try await ReaderTestVault.make(pdf: "Attachments/paper.pdf")
        let defaults = try ReaderTestDefaults.make()
        defer {
            ReaderTestDefaults.forget(objectID: vault.paperID, in: defaults)
            vault.remove()
        }
        let url = vault.attachmentURL("Attachments/paper.pdf")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ReaderTestPDF.write(ReaderTestPDF.textDocumentData(), to: url)
        ReaderPositionStore(defaults: defaults).remember(2, for: vault.paperID)

        let reader = ReaderModel(
            objectID: vault.paperID,
            client: vault.client,
            defaults: defaults,
            router: ReaderNoteRouter()
        )
        await reader.load()
        #expect(reader.phase == .ready)
        #expect(reader.pageIndex == 2)
        #expect(reader.pageCount == 3)
        reader.stop()
    }
}
