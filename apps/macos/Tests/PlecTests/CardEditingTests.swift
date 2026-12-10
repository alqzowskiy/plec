import Foundation
import PlecCore
import Testing

@testable import Plec

extension TestSpace {
    func create(_ type: ObjectType, title: String, fields: [Field], body: String = "") async throws -> ObjectDetail {
        let draft = ObjectDraft(objectType: type, title: title, fields: fields, tags: [], body: body)
        return try await client.perform { try $0.createObject(draft: draft) }
    }

    func editor(for id: String) async -> ObjectEditorModel {
        let editor = ObjectEditorModel(objectID: id, client: client, registry: OpenEditors())
        await editor.load()
        return editor
    }
}

@MainActor
@Suite(.serialized)
struct CardEditingTests {
    @Test
    func anIdeaOffersDirectionsButNotThePipelineStage() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let idea = try await space.create(.idea, title: "Reward rare strategies")
        let editor = await space.editor(for: idea.id)

        #expect(editor.propertySpecs.map(\.name) == ["status", "directions"])
    }

    @Test
    func anIdeaThatAlreadyHasAPipelineStageKeepsShowingIt() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let idea = try await space.create(
            .idea,
            title: "Collect rare strategies",
            fields: [Field(name: "pipeline_stage", value: .text(value: "collect"))]
        )
        let editor = await space.editor(for: idea.id)

        #expect(editor.propertySpecs.map(\.name) == ["status", "directions", "pipeline_stage"])
    }
}
