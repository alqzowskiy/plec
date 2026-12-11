import AppKit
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

    private func newCard(_ type: ObjectType, in space: TestSpace) -> (ObjectEditorModel, NewObjectRequest) {
        let editor = ObjectEditorModel(
            objectID: UUID().uuidString.lowercased(),
            client: space.client,
            registry: OpenEditors()
        )
        let request = NewObjectRequest(
            objectType: type,
            fields: ObjectEditorModel.fields(of: type, in: space.client.workspace)
        )
        editor.begin(request)
        return (editor, request)
    }

    @Test
    func aNewCardStartsWithAnEmptyTitleAndWritesNothing() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let (editor, _) = newCard(.concept, in: space)
        var discarded: [String] = []
        editor.onDiscarded = { discarded.append($0) }

        #expect(editor.isNew)
        #expect(editor.title.isEmpty)
        #expect(editor.detail?.objectType == .concept)
        editor.setList("aliases", to: ["H"])

        #expect(await editor.saveBeforeLeaving() == .nothingPending)
        #expect(try await space.objects().isEmpty)
        #expect(discarded == [editor.objectID])
    }

    @Test
    func namingANewCardWritesItUnderItsOwnID() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let (editor, _) = newCard(.idea, in: space)
        var created: [String] = []
        editor.onCreated = { created.append($0) }

        editor.title = "  Reward rare strategies "
        await editor.commitTitle()

        let saved = try await space.object(editor.objectID)
        #expect(saved.title == "Reward rare strategies")
        #expect(saved.objectType == .idea)
        #expect(saved.fields.text("status") == "raw")
        #expect(!editor.isNew)
        #expect(editor.title == "Reward rare strategies")
        #expect(created == [editor.objectID])
        editor.bodyText = "Rare strategies teach more."
        #expect(await editor.saveBeforeLeaving() == .saved)
        #expect(try await space.object(editor.objectID).body.hasPrefix("Rare strategies teach more."))
    }

    @Test
    func aNewCardWithTextButNoTitleIsNamedAfterItsFirstLine() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let (editor, _) = newCard(.concept, in: space)
        editor.bodyText = "## Entropy measures **surprise**\n\nMore detail."

        #expect(await editor.saveBeforeLeaving() == .saved)

        let saved = try await space.object(editor.objectID)
        #expect(saved.title == "Entropy measures surprise")
        #expect(saved.body.hasPrefix("## Entropy measures **surprise**"))
    }

    @Test
    func aNewCardThatWasThrownAwayIsNotWrittenEvenWithText() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let (editor, request) = newCard(.direction, in: space)
        editor.title = "Abandoned"
        request.cancel()

        #expect(!editor.needsSaving)
        #expect(await editor.saveBeforeLeaving() == .nothingPending)
        #expect(try await space.objects().isEmpty)
    }

    @Test
    func aDraftIsNamedOnlyAfterItsFirstLineIsFinished() {
        #expect(DraftTitle.fromBody("Entr", requiresFinishedLine: true) == nil)
        #expect(DraftTitle.fromBody("Entr", requiresFinishedLine: false) == "Entr")
        #expect(DraftTitle.fromBody("\n\n# Heading **bold**\nrest", requiresFinishedLine: true) == "Heading bold")
        #expect(
            DraftTitle.fromBody("- [ ] See [[Concepts/Entropy|entropy]] and [[Mode Collapse]]\n", requiresFinishedLine: true)
                == "See entropy and Mode Collapse"
        )
        #expect(DraftTitle.fromBody("   \n\n", requiresFinishedLine: false) == nil)
        let long = Array(repeating: "word", count: 40).joined(separator: " ")
        let title = DraftTitle.fromBody(long, requiresFinishedLine: false) ?? ""
        #expect(!title.isEmpty && title.count <= DraftTitle.limit)
        #expect(title.hasSuffix("word"))
        #expect(DraftTitle.fromBody("See [[Concepts/Entropy]]\n", requiresFinishedLine: true) == "See Entropy")
    }

    @Test
    func aDirectionDescriptionOpensAsTheFirstParagraphOfItsText() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let direction = try await space.create(
            .direction,
            title: "Mode collapse",
            fields: [Field(name: "description", value: .text(value: "Why models drift."))],
            body: "Notes."
        )
        let file = space.root.appending(path: direction.path)
        let before = try String(contentsOf: file, encoding: .utf8)
        let editor = await space.editor(for: direction.id)

        #expect(editor.bodyText.trimmingCharacters(in: .newlines) == "Why models drift.\n\nNotes.")
        #expect(editor.propertySpecs.isEmpty)
        #expect(!editor.hasUnsavedEdits)
        #expect(await editor.saveBeforeLeaving() == .nothingPending)
        #expect(try String(contentsOf: file, encoding: .utf8) == before)

        editor.bodyText = "Why models drift.\n\nNotes, revised."
        await editor.flush()

        let saved = try await space.object(direction.id)
        #expect(saved.body.trimmingCharacters(in: .newlines) == "Why models drift.\n\nNotes, revised.")
        #expect(saved.fields.value(named: "description") == nil)
        #expect(!editor.hasUnsavedEdits)
    }

    @Test
    func editingOnlyTheTagsOfADirectionKeepsItsDescription() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let direction = try await space.create(
            .direction,
            title: "Data attribution",
            fields: [Field(name: "description", value: .text(value: "Tracing behavior to data."))]
        )
        let editor = await space.editor(for: direction.id)

        editor.tags = ["attribution"]
        await editor.flush()

        let saved = try await space.object(direction.id)
        #expect(saved.tags == ["attribution"])
        #expect(saved.fields.text("description") == "Tracing behavior to data.")
        #expect(saved.body.isEmpty)
    }

    @Test
    func theAppKeepsANewCardInMemoryUntilItIsNamed() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "plec-new-card-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel()
        await model.openVault(at: root.path(percentEncoded: false))

        await model.createObject(of: .concept)

        let id = try #require(model.selectedObjectID)
        #expect(model.selection == .objects(.concept))
        #expect(model.newObjectRequest(for: id)?.objectType == .concept)
        await model.refreshSidebar()
        #expect(model.counts.concepts == 0)

        await model.trashObject(id: id)
        #expect(model.selectedObjectID == nil)
        #expect(model.newObjectRequest(for: id) == nil)
    }

    @Test
    func followingALinkToSomethingMissingAsksWhatToCreate() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "plec-missing-link-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel()
        await model.openVault(at: root.path(percentEncoded: false))

        let outcome = await model.openLink(target: "Concepts/Entropy")

        #expect(outcome == .missing("Entropy"))
        await model.refreshSidebar()
        #expect(model.counts.concepts == 0 && model.counts.ideas == 0)

        await model.createObject(of: .idea, title: "Entropy")
        #expect(model.selection == .objects(.idea))
        let id = try #require(model.selectedObjectID)
        #expect(model.newObjectRequest(for: id) == nil)
        #expect(await model.openLink(target: "Entropy") == .opened)
        #expect(model.selectedObjectID == id)
    }

    @Test
    func eachKindOfCardGuidesItsOwnText() throws {
        let concept = try #require(TypeCatalog.research.appearance(of: .concept).bodyGuidance)
        let idea = try #require(TypeCatalog.research.appearance(of: .idea).bodyGuidance)
        let direction = try #require(TypeCatalog.research.appearance(of: .direction).bodyGuidance)
        #expect(Set([concept, idea, direction]).count == 3)
        #expect(concept.contains("example"))
        #expect(idea.contains("test"))
        #expect(direction.contains("questions"))

        let path = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let russian = try #require(Bundle(path: path))
        for key in [concept, idea, direction, "Name this concept"] {
            let translated = russian.localizedString(forKey: key, value: nil, table: nil)
            #expect(translated != key)
            #expect(!translated.contains("\u{2014}"))
        }
    }

    @Test
    func typingADirectionSuggestsMatchesAndOffersToCreateIt() {
        let directions = ["Mode Collapse", "Active Learning", "Information Theory", "Model Editing"]

        #expect(
            TokenSuggestions.entries(typed: "mo", candidates: directions, chosen: [], createsMissing: true)
                == [.existing("Mode Collapse"), .existing("Model Editing"), .create("mo")]
        )
        #expect(
            TokenSuggestions.entries(typed: "learn", candidates: directions, chosen: [], createsMissing: true)
                == [.existing("Active Learning"), .create("learn")]
        )
        #expect(
            TokenSuggestions.entries(typed: " mode collapse ", candidates: directions, chosen: [], createsMissing: true)
                == [.existing("Mode Collapse")]
        )
        #expect(
            TokenSuggestions.entries(typed: "", candidates: directions, chosen: ["Active Learning"], createsMissing: true)
                == [.existing("Mode Collapse"), .existing("Information Theory"), .existing("Model Editing")]
        )
        #expect(
            TokenSuggestions.entries(typed: "Mode Collapse", candidates: directions, chosen: ["mode collapse"], createsMissing: true)
                .isEmpty
        )
    }

    @Test
    func typingATagSuggestsMatchesAndOffersTheTypedTag() {
        #expect(
            TokenSuggestions.entries(typed: "div", candidates: ["diversity", "metrics"], chosen: [], createsMissing: false)
                == [.existing("diversity"), .add("div")]
        )
        #expect(TokenSuggestions.resolve("DIVERSITY", candidates: ["diversity"]) == "diversity")
        #expect(TokenSuggestions.resolve("novel", candidates: ["diversity"]) == "novel")
    }

    @Test
    func creatingADirectionFromACardFilesTheCardUnderIt() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let concept = try await space.create(.concept, title: "Output diversity")
        let editor = await space.editor(for: concept.id)

        await editor.fileUnderNewDirection(named: "  Mode   collapse ")
        await editor.fileUnderNewDirection(named: "Mode collapse")
        await editor.flush()

        #expect(editor.list("directions") == ["Mode collapse"])
        #expect(try await space.object(concept.id).fields.list("directions") == ["Mode collapse"])
        let objects = try await space.objects()
        let direction = try #require(objects.first { $0.objectType == .direction })
        #expect(direction.title == "Mode collapse")
        let members = try await space.object(direction.id).backlinks
        #expect(members.contains { $0.id == concept.id && $0.kind == "direction" })
    }

    @Test
    func anEmptyCardMakesRoomForEveryLineOfItsGuidance() throws {
        let controller = MarkdownEditorController()
        controller.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 100)
        let oneLine = controller.textView.intrinsicContentSize.height
        let guidance = try #require(TypeCatalog.research.appearance(of: .idea).bodyGuidance)

        controller.textView.placeholder = guidance
        #expect(controller.textView.intrinsicContentSize.height >= oneLine * 2.5)

        controller.setText("Typed")
        #expect(controller.textView.intrinsicContentSize.height < oneLine * 1.5)
    }

    @Test
    func theListStepsAsideWhenTheCardNeedsTheRoom() {
        #expect(AtlasLayout.listFits(windowWidth: 1360))
        #expect(!AtlasLayout.listFits(windowWidth: 900))
        #expect(AtlasLayout.listPlacement(windowWidth: 1360, showsDetail: true, isCollapsed: false, isDrawerOpen: false) == .column)
        #expect(AtlasLayout.listPlacement(windowWidth: 1360, showsDetail: true, isCollapsed: true, isDrawerOpen: false) == .hidden)
        #expect(AtlasLayout.listPlacement(windowWidth: 900, showsDetail: true, isCollapsed: false, isDrawerOpen: false) == .hidden)
        #expect(AtlasLayout.listPlacement(windowWidth: 900, showsDetail: true, isCollapsed: false, isDrawerOpen: true) == .drawer)
        #expect(AtlasLayout.listPlacement(windowWidth: 900, showsDetail: false, isCollapsed: true, isDrawerOpen: false) == .column)
    }

    @Test
    func theLinksPanelOpensOnlyWhereTheNoteKeepsRoomToWrite() {
        #expect(!DetailLayout.showsSidePanel(isOn: false, width: 1400, showsPDF: false))
        #expect(DetailLayout.showsSidePanel(isOn: true, width: 1094, showsPDF: false))
        #expect(!DetailLayout.showsSidePanel(isOn: true, width: 634, showsPDF: false))
        #expect(!DetailLayout.showsSidePanel(isOn: true, width: 900, showsPDF: true))
        #expect(DetailLayout.showsSidePanel(isOn: true, width: 0, showsPDF: false))
    }

    @Test
    func connectionsMergeLinksWithRelationsAndLeaveOutAttachments() {
        let entropy = ObjectRef(id: "a", objectType: .concept, title: "Entropy")
        let roadmap = ObjectRef(id: "b", objectType: .paper, title: "Roadmap")
        let links = [
            OutgoingLink(target: "Entropy", resolved: entropy),
            OutgoingLink(target: "Concepts/Missing thing", resolved: nil),
            OutgoingLink(target: "Attachments/figure.png", resolved: nil),
            OutgoingLink(target: "entropy", resolved: entropy),
            OutgoingLink(target: "missing  thing", resolved: nil),
        ]
        let relations = [
            RelationView(relationType: .supports, targetId: "a", target: entropy),
            RelationView(relationType: .partOf, targetId: "b", target: roadmap),
            RelationView(relationType: .buildsOn, targetId: "gone", target: nil),
        ]

        let rows = Connections.outgoing(links: links, relations: relations)

        #expect(rows.map(\.name) == ["Entropy", "Missing thing", "Roadmap", ""])
        #expect(rows.map(\.isMentioned) == [true, true, false, false])
        #expect(rows.map(\.relationTypes) == [[.supports], [], [.partOf], [.buildsOn]])
        #expect(rows.map(\.isMissing) == [false, true, false, true])
    }

    @Test
    func aLinkInTheTextCanBeGivenAType() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let entropy = try await space.create(.concept, title: "Entropy")
        let claim = try await space.create(.idea, title: "Surprise drives learning", body: "See [[Entropy]].")
        let editor = await space.editor(for: claim.id)

        func row() throws -> ConnectionRow {
            let detail = try #require(editor.detail)
            let rows = Connections.outgoing(links: detail.links, relations: detail.relations)
            #expect(rows.count == 1)
            return try #require(rows.first)
        }

        #expect(try row().relationTypes.isEmpty)
        #expect(try row().isMentioned)

        await editor.setRelation(to: entropy.id, as: .supports)
        #expect(try row().relationTypes == [.supports])
        await editor.setRelation(to: entropy.id, as: .buildsOn)
        #expect(try row().relationTypes == [.buildsOn])
        #expect(try await space.object(claim.id).relations.map(\.relationType) == [.buildsOn])

        await editor.setRelation(to: entropy.id, as: nil)
        #expect(try row().relationTypes.isEmpty)
        #expect(try row().isMentioned)
        #expect(try await space.object(entropy.id).backlinks.map(\.kind) == ["link"])
    }

    @Test
    func tabInTheLinkListChangesHowTheNewLinkRelates() {
        let model = LinkCompletionModel()
        #expect(model.relation == nil)

        model.cycleRelation(by: 1)
        #expect(model.relation == .supports)
        model.cycleRelation(by: 1)
        #expect(model.relation == .contradicts)
        model.cycleRelation(by: -1)
        model.cycleRelation(by: -1)
        #expect(model.relation == nil)
        model.cycleRelation(by: -1)
        #expect(model.relation == .relatesTo)
        #expect(LinkCompletionModel.relationChoices.count == 6)
        #expect(LinkCompletionModel.title(of: .buildsOn) == DisplayText.relation(.buildsOn))
    }
}
