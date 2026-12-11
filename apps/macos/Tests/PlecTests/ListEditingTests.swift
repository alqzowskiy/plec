import Foundation
import PlecCore
import Testing

@testable import Plec

@MainActor
struct ListTestSpace {
    let root: URL
    let model: AppModel

    static func make() async throws -> ListTestSpace {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "plec-views-\(UUID().uuidString)", directoryHint: .isDirectory)
        let model = AppModel(listViews: ListViewMemory(defaults: nil))
        await model.openVault(at: root.path(percentEncoded: false))
        try #require(model.phase == .ready)
        return ListTestSpace(root: root, model: model)
    }

    func client() throws -> VaultClient {
        try #require(model.client)
    }

    func create(
        _ type: ObjectType,
        _ title: String,
        fields: [Field] = [],
        tags: [String] = []
    ) async throws -> ObjectDetail {
        let draft = ObjectDraft(objectType: type, title: title, fields: fields, tags: tags, body: "")
        return try await client().perform { try $0.createObject(draft: draft) }
    }

    func object(_ id: String) async throws -> ObjectDetail {
        try await client().perform { try $0.getObject(id: id) }
    }

    func summary(of id: String) async throws -> ObjectSummary {
        let query = Self.everything
        let found = try await client().perform { try $0.listObjects(query: query) }.items
        return try #require(found.first { $0.id == id })
    }

    func fileText(of id: String) async throws -> String {
        let detail = try await object(id)
        let path = try client().workspace.absolutePath(relative: detail.path)
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    func changeBody(of id: String, to body: String) async throws {
        let current = try await object(id)
        let patch = ObjectPatch(title: nil, changedFields: [], clearedFields: [], tags: nil, body: body)
        _ = try await client().perform {
            try $0.updateObject(id: id, patch: patch, expectedRevision: current.revision)
        }
    }

    func field(_ name: String, of type: ObjectType) throws -> TypeField {
        try #require(model.fields(for: type).first { $0.name == name })
    }

    func remove() {
        if let workspace = model.client?.workspace {
            workspace.stopWatching()
            workspace.unsubscribeAll()
        }
        model.sync.close()
        try? FileManager.default.removeItem(at: root)
    }

    private static let everything = ListQuery(
        objectType: nil,
        direction: nil,
        tag: nil,
        status: nil,
        stance: nil,
        sort: .title,
        descending: false,
        limit: 0,
        offset: 0
    )
}

@MainActor
@Suite(.serialized)
struct ListEditingTests {
    @Test
    func movingACardWritesTheNewValueIntoTheFile() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        let created = try await space.create(.idea, "Collect rare strategies")
        let summary = try await space.summary(of: created.id)
        let status = try #require(space.model.kanbanField(for: .idea))
        #expect(status.name == "status")
        let edits = PendingEdits()
        let lane = { (summaries: [ObjectSummary]) in
            KanbanGrouping.lanes(for: summaries, by: status) { edits.value(of: "status", in: $0) }
                .first { $0.items.contains { $0.id == created.id } }?.value
        }
        #expect(lane([summary]) == "raw")

        let outcome = await edits.perform(
            .field("status", KanbanGrouping.fieldValue(forLane: "tested", in: status)),
            on: summary,
            using: space.model
        )

        #expect(outcome.isSaved)
        #expect(lane([summary]) == "tested")
        #expect(try await space.object(created.id).fields.text("status") == "tested")
        #expect(try await space.fileText(of: created.id).contains("status: tested"))
        #expect(space.model.alertMessage == nil)
        let reloaded = try await space.summary(of: created.id)
        #expect(lane([reloaded]) == "tested")
    }

    @Test
    func aCardMovedIntoNoValueClearsTheField() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        let created = try await space.create(
            .idea,
            "Stage me",
            fields: [Field(name: "pipeline_stage", value: .text(value: "train"))]
        )
        let stage = try space.field("pipeline_stage", of: .idea)
        let edits = PendingEdits()
        let outcome = await edits.perform(
            .field("pipeline_stage", KanbanGrouping.fieldValue(forLane: nil, in: stage)),
            on: try await space.summary(of: created.id),
            using: space.model
        )
        #expect(outcome.isSaved)
        #expect(try await space.object(created.id).fields.value(named: "pipeline_stage") == nil)
        #expect(!(try await space.fileText(of: created.id).contains("pipeline_stage")))
    }

    @Test
    func aCardChangedElsewhereSnapsBackAndSaysSo() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        let created = try await space.create(.idea, "Measure diversity")
        let stale = try await space.summary(of: created.id)
        try await space.changeBody(of: created.id, to: "Rewritten by an agent")
        let status = try space.field("status", of: .idea)
        let edits = PendingEdits()

        let outcome = await edits.perform(.field("status", .text(value: "dropped")), on: stale, using: space.model)

        #expect(outcome == .conflict)
        let lanes = KanbanGrouping.lanes(for: [stale], by: status) { edits.value(of: "status", in: $0) }
        #expect(lanes.first { $0.value == "raw" }?.items.map(\.id) == [created.id])
        #expect(try await space.object(created.id).fields.text("status") == "raw")
        #expect(try await space.fileText(of: created.id).contains("Rewritten by an agent"))
        #expect(space.model.alertMessage?.contains("Measure diversity") == true)
    }

    @Test
    func aTableCellEditWritesTheFile() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        let created = try await space.create(.paper, "Scaling laws")
        let summary = try await space.summary(of: created.id)
        let edits = PendingEdits()
        let venue = try space.field("venue", of: .paper)
        let year = try space.field("year", of: .paper)
        guard case .set(let typedVenue) = FieldInput.parse("NeurIPS", for: venue),
            case .set(let typedYear) = FieldInput.parse("2020", for: year)
        else {
            Issue.record("typed values were not read")
            return
        }

        #expect(await edits.perform(.field("venue", typedVenue), on: summary, using: space.model).isSaved)
        #expect(await edits.perform(.field("year", typedYear), on: summary, using: space.model).isSaved)
        #expect(await edits.perform(.tags(["scaling", "compute"]), on: summary, using: space.model).isSaved)

        #expect(edits.value(of: "venue", in: summary) == .text(value: "NeurIPS"))
        #expect(edits.tags(of: summary) == ["scaling", "compute"])
        let saved = try await space.object(created.id)
        #expect(saved.fields.text("venue") == "NeurIPS")
        #expect(saved.fields.integer("year") == 2020)
        #expect(saved.tags == ["scaling", "compute"])
        let text = try await space.fileText(of: created.id)
        #expect(text.contains("venue: NeurIPS"))
        #expect(text.contains("year: 2020"))
        #expect(space.model.alertMessage == nil)
    }

    @Test
    func clearingACellRemovesTheValue() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        let created = try await space.create(
            .paper,
            "Old venue",
            fields: [Field(name: "venue", value: .text(value: "Workshop"))]
        )
        let venue = try space.field("venue", of: .paper)
        #expect(FieldInput.parse("  ", for: venue) == .clear)
        let outcome = await PendingEdits().perform(
            .field("venue", nil),
            on: try await space.summary(of: created.id),
            using: space.model
        )
        #expect(outcome.isSaved)
        #expect(try await space.object(created.id).fields.text("venue") == nil)
    }

    @Test
    func anUnchangedValueWritesNothing() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        let created = try await space.create(.idea, "Leave me be")
        let summary = try await space.summary(of: created.id)
        let edits = PendingEdits()
        #expect(!edits.changes(.field("status", .text(value: "raw")), in: summary))
        #expect(await edits.perform(.field("status", .text(value: "raw")), on: summary, using: space.model).isSaved)
        #expect(try await space.object(created.id).revision == summary.revision)
    }

    @Test
    func anEditToTheOpenObjectGoesThroughItsEditor() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        let created = try await space.create(.paper, "Open paper")
        let summary = try await space.summary(of: created.id)
        let registry = OpenEditors()
        let editor = ObjectEditorModel(objectID: created.id, client: try space.client(), registry: registry)
        await editor.load()
        editor.bodyText = "Typed a moment ago"

        let outcome = await space.model.apply(
            .field("status", .text(value: "read")),
            to: summary,
            editors: registry
        )

        #expect(outcome.isSaved)
        #expect(editor.text("status") == "read")
        #expect(!editor.hasUnsavedEdits)
        #expect(!editor.hasConflict)
        let saved = try await space.object(created.id)
        #expect(saved.fields.text("status") == "read")
        #expect(saved.body.contains("Typed a moment ago"))
    }

    @Test
    func anOpenObjectChangedElsewhereShowsItsConflict() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        let created = try await space.create(.paper, "Contested paper")
        let summary = try await space.summary(of: created.id)
        let registry = OpenEditors()
        let editor = ObjectEditorModel(objectID: created.id, client: try space.client(), registry: registry)
        await editor.load()
        try await space.changeBody(of: created.id, to: "Changed by someone else")

        let outcome = await space.model.apply(.field("stance", .text(value: "supports")), to: summary, editors: registry)

        #expect(outcome == .conflict)
        #expect(editor.hasConflict)
        #expect(try await space.object(created.id).fields.text("stance") == "unknown")
    }
}
