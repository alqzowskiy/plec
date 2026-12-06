import Foundation
import PluraCore
import Testing

@testable import Plura

@Suite
struct ReaderNoteTests {
    private let quote = QuoteFormatter.block(text: "Different users tend to\nproduce less distinct ideas", pageNumber: 4)

    private func replaceBodyElsewhere(in vault: ReaderTestVault, with body: String) async throws {
        let paperID = vault.paperID
        let current = try await vault.client.perform { try $0.getObject(id: paperID) }
        let patch = ObjectPatch(title: nil, changedFields: [], clearedFields: [], tags: nil, body: body)
        _ = try await vault.client.perform {
            try $0.updateObject(id: paperID, patch: patch, expectedRevision: current.revision)
        }
    }

    @Test
    func quoteIsSavedToTheFileWhenThePaperIsNotOpen() async throws {
        let vault = try await ReaderTestVault.make(body: "Notes on the paper.\n")
        defer {
            vault.remove()
        }
        let appender = NoteAppender(client: vault.client, router: ReaderNoteRouter())

        let destination = try await appender.append(quote, to: vault.paperID)

        #expect(destination == .file)
        let body = try await vault.body()
        #expect(body == "Notes on the paper.\n\n> Different users tend to produce less distinct ideas\n\n(p. 4)\n")
    }

    @Test
    func openEditorShowsTheQuoteAndKeepsUnsavedTyping() async throws {
        let vault = try await ReaderTestVault.make(body: "Notes on the paper.\n")
        defer {
            vault.remove()
        }
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()
        let router = ReaderNoteRouter()
        router.register(editor)
        editor.bodyText = "Notes on the paper.\nA thought typed a moment ago."

        let destination = try await NoteAppender(client: vault.client, router: router).append(quote, to: vault.paperID)

        #expect(destination == .openEditor)
        let expected =
            "Notes on the paper.\nA thought typed a moment ago.\n\n> Different users tend to produce less distinct ideas\n\n(p. 4)\n"
        #expect(editor.bodyText == expected)
        #expect(!editor.hasConflict)
        #expect(!editor.hasUnsavedEdits)
        #expect(try await vault.body() == expected)
    }

    @Test
    func openEditorPicksUpOutsideChangesBeforeAppending() async throws {
        let vault = try await ReaderTestVault.make(body: "First draft.\n")
        defer {
            vault.remove()
        }
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()
        let router = ReaderNoteRouter()
        router.register(editor)
        try await replaceBodyElsewhere(in: vault, with: "Rewritten by an agent.\n")

        _ = try await NoteAppender(client: vault.client, router: router).append(quote, to: vault.paperID)

        let expected = "Rewritten by an agent.\n\n> Different users tend to produce less distinct ideas\n\n(p. 4)\n"
        #expect(editor.bodyText == expected)
        #expect(!editor.hasConflict)
        #expect(try await vault.body() == expected)
    }

    @Test
    func conflictingEditorLosesNeitherVersionOfTheQuote() async throws {
        let vault = try await ReaderTestVault.make(body: "First draft.\n")
        defer {
            vault.remove()
        }
        let editor = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        await editor.load()
        let router = ReaderNoteRouter()
        router.register(editor)
        editor.bodyText = "First draft.\nMy unsaved thought."
        try await replaceBodyElsewhere(in: vault, with: "Rewritten by an agent.\n")

        _ = try await NoteAppender(client: vault.client, router: router).append(quote, to: vault.paperID)

        #expect(editor.hasConflict)
        let quoted = "\n\n> Different users tend to produce less distinct ideas\n\n(p. 4)\n"
        #expect(editor.bodyText == "First draft.\nMy unsaved thought." + quoted)
        #expect(try await vault.body() == "Rewritten by an agent." + quoted)
    }

    @Test
    func routerForgetsEditorsThatAreGone() async throws {
        let vault = try await ReaderTestVault.make()
        defer {
            vault.remove()
        }
        let router = ReaderNoteRouter()
        var editor: ObjectEditorModel? = ObjectEditorModel(objectID: vault.paperID, client: vault.client)
        if let editor {
            router.register(editor)
        }
        #expect(router.editor(for: vault.paperID) != nil)
        editor = nil
        #expect(router.editor(for: vault.paperID) == nil)
    }
}
