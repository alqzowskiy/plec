import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct PaperPDFEditorTests {
    private let pdf = Data("%PDF-1.7 arrived in the background".utf8)

    private func attachElsewhere(_ vault: ReaderTestVault, named name: String = "Arrived.pdf") async throws {
        let paperID = vault.paperID
        let bytes = pdf
        _ = try await vault.client.perform { try $0.attachPdf(id: paperID, suggestedName: name, bytes: bytes) }
    }

    private func stored(_ vault: ReaderTestVault) async throws -> ObjectDetail {
        let paperID = vault.paperID
        return try await vault.client.perform { try $0.getObject(id: paperID) }
    }

    @Test
    func aPDFArrivingWhileTheNoteIsBeingTypedKeepsTheTyping() async throws {
        let vault = try await ReaderTestVault.make(body: "First thoughts.\n")
        defer {
            vault.remove()
        }
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()
        editor.bodyText = "First thoughts.\nA sentence typed during the download."

        try await attachElsewhere(vault)
        await editor.remoteMayHaveChanged()

        #expect(!editor.hasConflict)
        #expect(editor.text("pdf") == "Attachments/Arrived.pdf")
        #expect(editor.bodyText == "First thoughts.\nA sentence typed during the download.")
        await editor.flush()
        let saved = try await stored(vault)
        #expect(saved.body == "First thoughts.\nA sentence typed during the download.\n")
        #expect(saved.fields.text("pdf") == "Attachments/Arrived.pdf")
    }

    @Test
    func aSaveThatRacesTheDownloadIsRetriedInsteadOfConflicting() async throws {
        let vault = try await ReaderTestVault.make(body: "First thoughts.\n")
        defer {
            vault.remove()
        }
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()
        editor.bodyText = "First thoughts.\nSaved right after the PDF landed."

        try await attachElsewhere(vault)
        await editor.flush()

        #expect(!editor.hasConflict)
        #expect(editor.actionFailure == nil)
        let saved = try await stored(vault)
        #expect(saved.body == "First thoughts.\nSaved right after the PDF landed.\n")
        #expect(saved.fields.text("pdf") == "Attachments/Arrived.pdf")
        #expect(editor.text("pdf") == "Attachments/Arrived.pdf")
    }

    @Test
    func anOutsideEditOfTheNoteItselfStillAsksWhichVersionToKeep() async throws {
        let vault = try await ReaderTestVault.make(body: "First thoughts.\n")
        defer {
            vault.remove()
        }
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()
        editor.bodyText = "First thoughts.\nMine."
        let paperID = vault.paperID
        let current = try await stored(vault)
        let patch = ObjectPatch(title: nil, changedFields: [], clearedFields: [], tags: nil, body: "Theirs.\n")
        _ = try await vault.client.perform {
            try $0.updateObject(id: paperID, patch: patch, expectedRevision: current.revision)
        }

        await editor.remoteMayHaveChanged()

        #expect(editor.hasConflict)
        #expect(editor.bodyText == "First thoughts.\nMine.")
    }

    @Test
    func attachingAFileShowsItWithoutLosingTyping() async throws {
        let vault = try await ReaderTestVault.make(body: "Notes.\n")
        defer {
            vault.remove()
        }
        let file = vault.folder.file("Chapter 3.pdf")
        try pdf.write(to: file)
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()
        editor.bodyText = "Notes.\nStill typing."

        await editor.attachPDF(from: file)

        #expect(editor.actionFailure == nil)
        #expect(!editor.hasConflict)
        #expect(editor.text("pdf") == "Attachments/Chapter 3.pdf")
        #expect(editor.bodyText == "Notes.\nStill typing.")
        let copied = vault.attachmentURL("Attachments/Chapter 3.pdf")
        #expect(try Data(contentsOf: copied) == pdf)
    }

    @Test
    func attachingSomethingThatIsNotAPDFSaysSo() async throws {
        let vault = try await ReaderTestVault.make(body: "Notes.\n")
        defer {
            vault.remove()
        }
        let file = vault.folder.file("page.pdf")
        try Data("<html>not a pdf</html>".utf8).write(to: file)
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()

        await editor.attachPDF(from: file)

        #expect(editor.actionFailure != nil)
        #expect(editor.text("pdf").isEmpty)
    }
}
