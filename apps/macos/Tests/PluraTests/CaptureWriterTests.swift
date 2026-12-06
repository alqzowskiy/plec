import Foundation
import PluraCore
import Testing

@testable import Plura

struct CaptureTestSpace {
    let url: URL
    let workspace: Workspace

    var path: String {
        workspace.rootPath()
    }

    static func make() throws -> CaptureTestSpace {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "plura-capture-\(UUID().uuidString)", directoryHint: .isDirectory)
        let workspace = try Workspace.open(
            path: url.path(percentEncoded: false),
            language: .english,
            seedsStarterData: false
        )
        return CaptureTestSpace(url: url, workspace: workspace)
    }

    static func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "plura-capture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func remove() {
        workspace.stopWatching()
        workspace.unsubscribeAll()
        try? FileManager.default.removeItem(at: url)
    }
}

nonisolated enum CaptureFakeArxiv {
    static func importer(tags: [String] = [], created: Bool = true) -> CaptureWriter.Importer {
        { workspace, _ in
            let detail = try workspace.createObject(
                draft: ObjectDraft(
                    objectType: .paper,
                    title: "Attention Is All You Need",
                    fields: [Field(name: "arxiv_id", value: .text(value: "1706.03762"))],
                    tags: tags,
                    body: ""
                )
            )
            return ImportOutcome(created: created, object: detail)
        }
    }

    static let failing: CaptureWriter.Importer = { _, _ in
        throw PluraFailure.Network(message: "arXiv is unreachable")
    }
}

@Suite
struct CaptureWriterTests {
    private func intent(_ input: String) throws -> CaptureIntent {
        try #require(CaptureIntent.parse(input))
    }

    private func inboxIDs(_ workspace: Workspace) throws -> [String] {
        try CaptureWriter.inbox(in: workspace).items.map(\.id)
    }

    @Test
    func anIdeaIsSavedWithTheRawStatusAndTheInboxTag() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let result = try CaptureWriter.save(
            try intent("Try #ml contrastive loss\nsecond line\n\nthird"),
            in: space.workspace
        )
        #expect(result.isNew)
        #expect(result.objectType == .idea)
        #expect(result.title == "Try contrastive loss")

        let page = try CaptureWriter.inbox(in: space.workspace)
        #expect(page.total == 1)
        #expect(page.items.map(\.id) == [result.id])

        let detail = try space.workspace.getObject(id: result.id)
        #expect(detail.objectType == .idea)
        #expect(detail.title == "Try contrastive loss")
        #expect(detail.body.trimmingCharacters(in: .whitespacesAndNewlines) == "second line\n\nthird")
        #expect(Set(detail.tags) == ["ml", "inbox"])
        #expect(detail.fields.text("status") == "raw")
    }

    @Test
    func theSavedIdeaCanBeFoundByTagAndSurvivesReopening() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        _ = try CaptureWriter.save(try intent("Remember the ablation"), in: space.workspace)
        let reopened = try Workspace.open(path: space.path, language: .english, seedsStarterData: false)
        let titles = try CaptureWriter.inbox(in: reopened).items.map(\.title)
        #expect(titles == ["Remember the ablation"])
    }

    @Test
    func savingIntoAnotherSpaceOpensItWithoutStarterData() throws {
        let folder = try CaptureTestSpace.makeFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let path = folder.path(percentEncoded: false)
        let result = try CaptureWriter.save(try intent("Side thought #later"), toSpaceAt: path)
        #expect(result.objectType == .idea)

        let reopened = try Workspace.open(path: path, language: .english, seedsStarterData: false)
        let counts = try reopened.counts()
        #expect(counts.ideas == 1)
        #expect(counts.papers == 0)
        #expect(counts.concepts == 0)
        #expect(counts.directions == 0)
        #expect(try CaptureWriter.inbox(in: reopened).items.map(\.id) == [result.id])
    }

    @Test
    func aMissingFolderIsRefusedAndNotCreated() throws {
        let missing = FileManager.default.temporaryDirectory
            .appending(path: "plura-capture-missing-\(UUID().uuidString)")
        let path = missing.path(percentEncoded: false)
        #expect(throws: CaptureError.self) {
            try CaptureWriter.save(try intent("Anything"), toSpaceAt: path)
        }
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test
    func anImportedPaperGetsTheCapturedTagsNextToItsOwn() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let result = try CaptureWriter.save(
            try intent("1706.03762 #reading"),
            in: space.workspace,
            importer: CaptureFakeArxiv.importer(tags: ["existing"])
        )
        #expect(result.objectType == .paper)
        #expect(result.isNew)
        let detail = try space.workspace.getObject(id: result.id)
        #expect(detail.tags == ["existing", "reading", "inbox"])
        #expect(try inboxIDs(space.workspace) == [result.id])
    }

    @Test
    func anAlreadyImportedPaperIsNotCreatedTwiceButEntersTheInbox() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let result = try CaptureWriter.save(
            try intent("https://arxiv.org/abs/1706.03762"),
            in: space.workspace,
            importer: CaptureFakeArxiv.importer(created: false)
        )
        #expect(!result.isNew)
        #expect(try inboxIDs(space.workspace) == [result.id])
    }

    @Test
    func aPaperThatAlreadyHasEveryTagIsLeftUntouched() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let importer: CaptureWriter.Importer = { workspace, _ in
            let detail = try workspace.createObject(
                draft: ObjectDraft(
                    objectType: .paper,
                    title: "Known paper",
                    fields: [],
                    tags: ["inbox", "Reading"],
                    body: ""
                )
            )
            return ImportOutcome(created: false, object: detail)
        }
        let result = try CaptureWriter.save(try intent("1706.03762 #reading"), in: space.workspace, importer: importer)
        let detail = try space.workspace.getObject(id: result.id)
        #expect(detail.tags == ["inbox", "Reading"])
    }

    @Test
    func aFailedImportSurfacesTheErrorAndSavesNothing() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        do {
            _ = try CaptureWriter.save(
                try intent("1706.03762"),
                in: space.workspace,
                importer: CaptureFakeArxiv.failing
            )
            Issue.record("the import was expected to fail")
        } catch {
            #expect(describe(error) == "arXiv is unreachable")
        }
        #expect(try CaptureWriter.inbox(in: space.workspace).total == 0)
        #expect(try space.workspace.counts().papers == 0)
    }

    @Test
    func doneRemovesOnlyTheInboxTag() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let result = try CaptureWriter.save(try intent("Idea #ml #nlp"), in: space.workspace)
        #expect(try inboxIDs(space.workspace) == [result.id])

        try CaptureWriter.removeInboxTag(from: result.id, in: space.workspace)

        #expect(try inboxIDs(space.workspace).isEmpty)
        let detail = try space.workspace.getObject(id: result.id)
        #expect(detail.tags == ["ml", "nlp"])
        #expect(detail.title == "Idea")
    }

    @Test
    func doneWorksWhenInboxIsTheOnlyTagAndWhenRepeated() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let result = try CaptureWriter.save(try intent("Lonely idea"), in: space.workspace)
        try CaptureWriter.removeInboxTag(from: result.id, in: space.workspace)
        #expect(try space.workspace.getObject(id: result.id).tags.isEmpty)

        let revision = try space.workspace.getObject(id: result.id).revision
        try CaptureWriter.removeInboxTag(from: result.id, in: space.workspace)
        #expect(try space.workspace.getObject(id: result.id).revision == revision)
    }

    @Test
    func doneUsesTheCurrentRevisionAndKeepsLaterEdits() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let result = try CaptureWriter.save(try intent("Edited elsewhere #ml"), in: space.workspace)
        let stale = try space.workspace.getObject(id: result.id)
        _ = try space.workspace.updateObject(
            id: result.id,
            patch: ObjectPatch(
                title: nil,
                changedFields: [],
                clearedFields: [],
                tags: nil,
                body: "Added after capture."
            ),
            expectedRevision: stale.revision
        )

        try CaptureWriter.removeInboxTag(from: result.id, in: space.workspace)

        let detail = try space.workspace.getObject(id: result.id)
        #expect(detail.tags == ["ml"])
        #expect(detail.body.contains("Added after capture."))
        #expect(detail.revision != stale.revision)
    }

    @Test
    func doneIsMatchedCaseInsensitively() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        let created = try space.workspace.createObject(
            draft: ObjectDraft(objectType: .concept, title: "Shouting", fields: [], tags: ["INBOX", "keep"], body: "")
        )
        #expect(try inboxIDs(space.workspace) == [created.id])
        try CaptureWriter.removeInboxTag(from: created.id, in: space.workspace)
        #expect(try space.workspace.getObject(id: created.id).tags == ["keep"])
    }

    @Test
    func theInboxHoldsOnlyTaggedObjectsAndHonoursTheLimit() throws {
        let space = try CaptureTestSpace.make()
        defer {
            space.remove()
        }
        _ = try space.workspace.createObject(
            draft: ObjectDraft(objectType: .idea, title: "Untagged", fields: [], tags: ["other"], body: "")
        )
        let first = try CaptureWriter.save(try intent("First"), in: space.workspace)
        let second = try CaptureWriter.save(try intent("Second"), in: space.workspace)
        let page = try CaptureWriter.inbox(in: space.workspace)
        #expect(page.total == 2)
        #expect(Set(page.items.map(\.id)) == [first.id, second.id])
        let limited = try CaptureWriter.inbox(in: space.workspace, limit: 1)
        #expect(limited.items.count == 1)
        #expect(limited.total == 2)
    }

    @Test
    func foldersAreComparedByTheirResolvedPath() throws {
        let folder = try CaptureTestSpace.makeFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let path = folder.path(percentEncoded: false)
        let link = FileManager.default.temporaryDirectory
            .appending(path: "plura-capture-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        defer {
            try? FileManager.default.removeItem(at: link)
        }
        #expect(CaptureWriter.isSameFolder(path, path + "/"))
        #expect(CaptureWriter.isSameFolder(path, link.path(percentEncoded: false)))
        #expect(!CaptureWriter.isSameFolder(path, NSTemporaryDirectory()))
        #expect(CaptureWriter.isSameFolder("/tmp/plura-no-such-folder/", "/tmp/plura-no-such-folder"))
        #expect(!CaptureWriter.isSameFolder("/tmp/plura-no-such-folder", "/tmp/plura-other-folder"))
        #expect(!CaptureWriter.isSameFolder("", ""))
    }
}
