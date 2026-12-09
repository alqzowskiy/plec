import AppKit
import Foundation
import PDFKit
import PlecCore
import Synchronization
import Testing

@testable import Plec

struct TestSpace {
    let root: URL
    let client: VaultClient

    static func make() async throws -> TestSpace {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "plec-safety-\(UUID().uuidString)", directoryHint: .isDirectory)
        let path = root.path(percentEncoded: false)
        let workspace = try await Task.detached {
            try Workspace.open(path: path, language: .english, seedsStarterData: false)
        }.value
        return TestSpace(root: root, client: VaultClient(workspace: workspace))
    }

    func create(_ type: ObjectType = .idea, title: String, body: String = "") async throws -> ObjectDetail {
        let draft = ObjectDraft(objectType: type, title: title, fields: [], tags: [], body: body)
        return try await client.perform { try $0.createObject(draft: draft) }
    }

    func object(_ id: String) async throws -> ObjectDetail {
        try await client.perform { try $0.getObject(id: id) }
    }

    func update(_ id: String, body: String) async throws {
        let current = try await object(id)
        let patch = ObjectPatch(title: nil, changedFields: [], clearedFields: [], tags: nil, body: body)
        _ = try await client.perform {
            try $0.updateObject(id: id, patch: patch, expectedRevision: current.revision)
        }
    }

    func objects() async throws -> [ObjectSummary] {
        let query = ListQuery(
            objectType: nil,
            direction: nil,
            tag: nil,
            status: nil,
            stance: nil,
            sort: .title,
            descending: false,
            limit: 100,
            offset: 0
        )
        return try await client.perform { try $0.listObjects(query: query) }.items
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func trimmed(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
}

@MainActor
@Suite(.serialized)
struct EditorSafetyTests {
    @Test
    func leavingAfterAnOutsideChangeKeepsTheEditsAsASeparateNote() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let note = try await space.create(title: "Field notes", body: "First draft")
        let editor = ObjectEditorModel(objectID: note.id, client: space.client, registry: OpenEditors())
        await editor.load()
        editor.bodyText = "My careful rewrite"
        try await space.update(note.id, body: "Written by an agent")
        await editor.remoteMayHaveChanged()
        #expect(editor.hasConflict)

        let outcome = await editor.saveBeforeLeaving()

        guard case .keptAsCopy(let copyTitle, nil) = outcome else {
            Issue.record("expected a copy, got \(outcome)")
            return
        }
        #expect(trimmed(try await space.object(note.id).body) == "Written by an agent")
        let objects = try await space.objects()
        #expect(objects.count == 2)
        let copy = try #require(objects.first { $0.id != note.id })
        #expect(copy.title == copyTitle)
        #expect(copy.title.hasPrefix("Field notes"))
        #expect(trimmed(try await space.object(copy.id).body) == "My careful rewrite")
        #expect(!editor.needsSaving)
        #expect(await editor.saveBeforeLeaving() == .nothingPending)
    }

    @Test
    func aConflictFoundWhileLeavingAlsoKeepsTheEdits() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let note = try await space.create(title: "Reading list", body: "Original")
        let editor = ObjectEditorModel(objectID: note.id, client: space.client, registry: OpenEditors())
        await editor.load()
        editor.bodyText = "Edited just before closing"
        try await space.update(note.id, body: "Changed in another editor")

        let outcome = await editor.saveBeforeLeaving()

        guard case .keptAsCopy(_, nil) = outcome else {
            Issue.record("expected a copy, got \(outcome)")
            return
        }
        let bodies = try await space.objects().asyncMap { try await space.object($0.id).body }
        #expect(bodies.map(trimmed).sorted() == ["Changed in another editor", "Edited just before closing"])
    }

    @Test
    func editsToANoteDeletedElsewhereAreKeptAsANewNote() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let note = try await space.create(title: "Draft", body: "Start")
        let editor = ObjectEditorModel(objectID: note.id, client: space.client, registry: OpenEditors())
        await editor.load()
        editor.bodyText = "Words worth keeping"
        _ = try await space.client.perform { try $0.trashObject(id: note.id) }

        let outcome = await editor.saveBeforeLeaving()

        guard case .keptAsCopy(let copyTitle, let reason?) = outcome else {
            Issue.record("expected a copy with a reason, got \(outcome)")
            return
        }
        #expect(!reason.isEmpty)
        let objects = try await space.objects()
        #expect(objects.map(\.title) == [copyTitle])
        #expect(trimmed(try await space.object(objects[0].id).body) == "Words worth keeping")
        #expect(await editor.saveBeforeLeaving() == .nothingPending)
    }

    @Test
    func pendingTitleAndBodyAreSavedWhenTheAppQuits() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let registry = OpenEditors()
        let note = try await space.create(title: "Untitled", body: "")
        let editor = ObjectEditorModel(objectID: note.id, client: space.client, registry: registry)
        await editor.load()
        #expect(!registry.hasUnsavedWork)
        #expect(registry.terminationReply { _ in } == .terminateNow)

        editor.title = "Typed but not committed"
        editor.bodyText = "Typed a moment ago"
        #expect(registry.hasUnsavedWork)
        let log = QuitLog()
        let reply = registry.terminationReply { shouldTerminate in
            log.answers.append(shouldTerminate)
        }
        #expect(reply == .terminateLater)
        await registry.terminationTask?.value

        #expect(log.answers == [true])
        let saved = try await space.object(note.id)
        #expect(saved.title == "Typed but not committed")
        #expect(trimmed(saved.body) == "Typed a moment ago")
        #expect(!registry.hasUnsavedWork)
    }

    @Test
    func aFailedSaveAtQuitCancelsTheQuitAndTellsTheUser() async throws {
        let space = try await TestSpace.make()
        let folder = space.root.appending(path: "Ideas", directoryHint: .isDirectory).path(percentEncoded: false)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
            space.remove()
        }
        let registry = OpenEditors()
        let log = QuitLog()
        registry.failureHandler = { message in
            log.messages.append(message)
        }
        let note = try await space.create(title: "Locked note", body: "Before")
        let editor = ObjectEditorModel(objectID: note.id, client: space.client, registry: registry)
        await editor.load()
        editor.bodyText = "After"
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)

        #expect(registry.terminationReply { answer in log.answers.append(answer) } == .terminateLater)
        await registry.terminationTask?.value

        #expect(log.answers == [false])
        #expect(log.messages.count == 1)
        #expect(log.messages.first?.contains("Locked note") == true)
        #expect(editor.needsSaving)
    }
}

@MainActor
@Suite(.serialized)
struct BoardSaveSafetyTests {
    private func note(_ id: String, x: Int64, text: String) -> BoardNode {
        CanvasSamples.node(id, kind: .text, x: x, y: 0, width: 200, height: 100, text: text)
    }

    private func board(in space: TestSpace) async throws -> (BoardScreenModel, BoardDocument) {
        let created = try await space.client.perform { try $0.createBoard(name: "Plan", sections: []) }
        let path = created.path
        let revision = created.revision
        let first = note("start", x: 0, text: "start")
        let start = try await space.client.perform {
            try $0.saveBoard(board: path, nodes: [first], edges: [], expectedRevision: revision)
        }
        let screen = BoardScreenModel(path: path, client: space.client)
        await screen.reload()
        return (screen, start)
    }

    @Test
    func aChangeSavedOverAnAgentEditIsCombinedNotDropped() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let (screen, start) = try await board(in: space)
        let path = start.path
        let agentNode = note("agent", x: 400, text: "Added by an agent")
        _ = try await space.client.perform {
            try $0.saveBoard(board: path, nodes: start.nodes + [agentNode], edges: [], expectedRevision: start.revision)
        }

        let mine = note("mine", x: 800, text: "Added by me")
        screen.commit(nodes: start.nodes + [mine], edges: [])
        await screen.savingTask?.value

        let stored = try await space.client.perform { try $0.readBoard(board: path) }
        #expect(Set(stored.nodes.map(\.id)) == ["start", "agent", "mine"])
        #expect(screen.saveNotice == .combined)
        #expect(screen.document?.revision == stored.revision)
        #expect(!screen.hasUnsavedChanges)
    }

    @Test
    func aChangeTheyDeletedIsKeptWhenIEditedIt() {
        let base = BoardContent(nodes: [note("a", x: 0, text: "A"), note("b", x: 300, text: "B")])
        var mine = base
        mine.nodes[1].text = "B, edited by me"
        mine.nodes.append(note("c", x: 600, text: "C"))
        let theirs = BoardContent(nodes: [note("a", x: 50, text: "A"), note("d", x: 900, text: "D")])

        let merged = BoardMerge.merge(base: base, mine: mine, theirs: theirs)

        #expect(merged.nodes.map(\.id) == ["a", "d", "b", "c"])
        #expect(merged.node(withId: "a")?.x == 50)
        #expect(merged.node(withId: "b")?.text == "B, edited by me")
        #expect(BoardMerge.merge(base: base, mine: mine, theirs: base) == mine)
    }

    @Test
    func edgesToRemovedCardsAreDroppedAfterCombining() {
        let base = BoardContent(nodes: [note("a", x: 0, text: "A"), note("b", x: 300, text: "B")])
        var mine = base
        mine.edges = [BoardEdge(id: "e", fromNode: "a", toNode: "b", fromSide: nil, toSide: nil, label: nil, color: nil)]
        let theirs = BoardContent(nodes: [note("a", x: 0, text: "A")])

        let merged = BoardMerge.merge(base: base, mine: mine, theirs: theirs)

        #expect(merged.nodes.map(\.id) == ["a"])
        #expect(merged.edges.isEmpty)
    }

    @Test
    func aFailedSaveKeepsTheChangeOnScreenAndRetries() async throws {
        let space = try await TestSpace.make()
        let boards = space.root.appending(path: "Boards", directoryHint: .isDirectory).path(percentEncoded: false)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: boards)
            space.remove()
        }
        let (screen, start) = try await board(in: space)
        let path = start.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: boards)

        let mine = note("mine", x: 800, text: "Not lost")
        screen.commit(nodes: start.nodes + [mine], edges: [])
        await screen.savingTask?.value

        guard case .failed = screen.saveNotice else {
            Issue.record("expected a failure notice, got \(String(describing: screen.saveNotice))")
            return
        }
        #expect(screen.document?.revision == start.revision)
        #expect(screen.hasUnsavedChanges)
        await screen.reload()
        await screen.savingTask?.value
        #expect(screen.document?.revision == start.revision)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: boards)
        screen.retrySaving()
        await screen.savingTask?.value

        let stored = try await space.client.perform { try $0.readBoard(board: path) }
        #expect(Set(stored.nodes.map(\.id)) == ["start", "mine"])
        #expect(screen.saveNotice == nil)
        #expect(!screen.hasUnsavedChanges)
    }
}

final class QuitLog {
    var answers: [Bool] = []
    var messages: [String] = []
}

nonisolated final class ScanRecorder: Sendable {
    let calls = Mutex<[(name: String, onMain: Bool)]>([])

    func record(_ name: String) {
        let onMain = Thread.isMainThread
        calls.withLock { $0.append((name, onMain)) }
    }

    var names: [String] {
        calls.withLock { $0.map(\.name) }
    }

    var ranOnMain: Bool {
        calls.withLock { $0.contains { $0.onMain } }
    }
}

@MainActor
@Suite(.serialized)
struct SpaceSafetyTests {
    @Test
    func openingAFolderNeverAddsExampleNotesOrScansDocuments() async throws {
        let parent = FileManager.default.temporaryDirectory
            .appending(path: "plec-open-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: parent)
        }
        let empty = parent.appending(path: "Empty", directoryHint: .isDirectory)
        let hiddenOnly = parent.appending(path: "Hidden only", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: hiddenOnly.appending(path: ".git", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        for folder in [empty, hiddenOnly] {
            let recorder = ScanRecorder()
            let model = AppModel()
            model.spaceFolderScanner = {
                recorder.record("scan")
                return []
            }
            await model.openVault(at: folder.path(percentEncoded: false))
            let client = try #require(model.client)
            let counts = try await client.perform { try $0.counts() }
            #expect(counts.papers + counts.concepts + counts.ideas + counts.directions + counts.boards == 0)
            let directions = try FileManager.default.contentsOfDirectory(
                atPath: folder.appending(path: "Directions").path(percentEncoded: false)
            )
            #expect(directions.isEmpty)
            #expect(recorder.names.isEmpty)
            client.workspace.stopWatching()
            client.workspace.unsubscribeAll()
        }
    }

    @Test
    func foundSpacesAreScannedOffTheMainThreadOnlyWhenAsked() async {
        let recorder = ScanRecorder()
        let model = AppModel()
        let found = Space(name: "Thesis", path: "/tmp/plec-found/Thesis", isCurrent: false, isAvailable: true)
        model.spaceFolderScanner = {
            recorder.record("scan")
            return [found]
        }
        model.refreshSpaces()
        #expect(recorder.names.isEmpty)
        #expect(model.foundSpaces.isEmpty)

        await model.refreshFoundSpaces()

        #expect(recorder.names == ["scan"])
        #expect(!recorder.ranOnMain)
        #expect(model.foundSpaces == [found])
    }

    @Test
    func theNewFolderPreviewWaitsForTypingToPause() async {
        let recorder = ScanRecorder()
        let preview = SpaceFolderPreview { name in
            recorder.record(name)
            return "/tmp/plec-preview/\(name)"
        }
        let early = Task {
            await preview.update(for: "T", after: .seconds(5))
        }
        early.cancel()
        await early.value
        let middle = Task {
            await preview.update(for: "Th", after: .seconds(5))
        }
        middle.cancel()
        await middle.value
        await preview.update(for: "Thesis", after: .milliseconds(20))

        #expect(recorder.names == ["Thesis"])
        #expect(!recorder.ranOnMain)
        #expect(preview.path == "/tmp/plec-preview/Thesis")

        await preview.update(for: "", after: .milliseconds(20))
        #expect(preview.path.isEmpty)
        #expect(recorder.names == ["Thesis"])
    }
}

@MainActor
@Suite(.serialized)
struct PDFBackupTests {
    private func highlighted(_ url: URL) throws -> (Data, Int) {
        let document = try #require(PDFDocument(data: try Data(contentsOf: url)))
        let selection = try #require(ReaderTestPDF.selection(of: "Participants wrote ideas", in: document))
        for item in PDFHighlights.make(from: selection, color: .yellow, in: document) {
            item.page.addAnnotation(item.annotation)
        }
        return (try #require(document.dataRepresentation()), document.pageCount)
    }

    @Test
    func theFirstChangeKeepsOneBackupOfTheOriginalInsideTheSpace() async throws {
        let relative = "Attachments/paper.pdf"
        let vault = try await ReaderTestVault.make(pdf: relative)
        let defaults = try ReaderTestDefaults.make()
        defer {
            ReaderTestDefaults.forget(objectID: vault.paperID, in: defaults)
            vault.remove()
        }
        let url = vault.attachmentURL(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = ReaderTestPDF.textDocumentData()
        try ReaderTestPDF.write(original, to: url)
        let reader = ReaderModel(objectID: vault.paperID, client: vault.client, defaults: defaults, router: ReaderNoteRouter())
        await reader.load()
        defer {
            reader.stop()
        }
        let backup = try #require(reader.backupURL())
        let root = URL(fileURLWithPath: vault.client.workspace.rootPath())
        #expect(
            backup.standardizedFileURL.path(percentEncoded: false)
                == root.appending(path: ".plec/backups/Attachments/paper.pdf").standardizedFileURL.path(percentEncoded: false)
        )

        let (first, pages) = try highlighted(url)
        try PDFFileSaver.save(first, to: url, expectedPageCount: pages, backup: backup)
        #expect(try Data(contentsOf: backup) == original)
        let (second, _) = try highlighted(url)
        try PDFFileSaver.save(second, to: url, expectedPageCount: pages, backup: backup)

        #expect(try Data(contentsOf: backup) == original)
        #expect(try Data(contentsOf: url) != original)
        #expect(!PDFHighlights.all(in: try #require(PDFDocument(url: url))).isEmpty)
        let besideBackup = try FileManager.default.contentsOfDirectory(
            atPath: backup.deletingLastPathComponent().path(percentEncoded: false)
        )
        #expect(besideBackup == ["paper.pdf"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path(percentEncoded: false)) == ["paper.pdf"])

        let counts = try await vault.client.perform { try $0.rebuildIndex() }
        #expect(counts.papers == 1)
        let hits = try await vault.client.perform { try $0.search(text: "paper", objectTypes: [], limit: 20) }
        #expect(hits.allSatisfy { $0.id == vault.paperID })
    }

    @Test
    func aFileThatWouldNotOpenIsNeverWrittenAndLeavesNoBackup() throws {
        let folder = try ReaderTestFolder()
        defer {
            folder.remove()
        }
        let url = folder.file("paper.pdf")
        let original = ReaderTestPDF.textDocumentData()
        try ReaderTestPDF.write(original, to: url)
        let backup = folder.url.appending(path: ".plec/backups/paper.pdf")

        #expect(throws: PDFSaveError.unreadableOutput) {
            try PDFFileSaver.save(original, to: url, expectedPageCount: 9, backup: backup)
        }

        #expect(try Data(contentsOf: url) == original)
        #expect(!FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)))
        #expect(folder.contents() == ["paper.pdf"])
    }
}

extension Array {
    fileprivate func asyncMap<Mapped>(_ transform: (Element) async throws -> Mapped) async rethrows -> [Mapped] {
        var mapped: [Mapped] = []
        for element in self {
            mapped.append(try await transform(element))
        }
        return mapped
    }
}
