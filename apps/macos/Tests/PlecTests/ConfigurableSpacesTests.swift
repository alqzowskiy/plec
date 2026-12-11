import Foundation
import PlecCore
import Testing

@testable import Plec

nonisolated final class RegistryLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func add(_ entry: String) {
        lock.lock()
        entries.append(entry)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer {
            lock.unlock()
        }
        return entries
    }
}

@MainActor
struct PresetSpace {
    let parent: URL
    let model: AppModel
    let log: RegistryLog

    static func make(
        _ preset: SpacePreset,
        named name: String = "Space",
        withStarterData: Bool = false,
        projectRoot: String? = nil,
        memory: NavigationMemory = NavigationMemory(defaults: nil)
    ) async throws -> PresetSpace {
        let parent = FileManager.default.temporaryDirectory
            .appending(path: "plec-presets-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let model = AppModel(navigationMemory: memory, listViews: ListViewMemory(defaults: nil))
        let log = RegistryLog()
        model.spaceRegistry = registry(in: parent, log: log)
        await model.createSpace(named: name, preset: preset, withStarterData: withStarterData, projectRoot: projectRoot)
        try #require(model.phase == .ready)
        return PresetSpace(parent: parent, model: model, log: log)
    }

    static func registry(in parent: URL, log: RegistryLog) -> SpaceRegistry {
        let base = parent.path(percentEncoded: false)
        return SpaceRegistry(
            newFolder: { name in
                URL(fileURLWithPath: base, isDirectory: true).appending(path: name).path(percentEncoded: false)
            },
            register: { name, path in
                log.add("register \(name) \(path)")
            },
            saveCurrent: { path in
                log.add("current \(path)")
            }
        )
    }

    var root: URL {
        URL(fileURLWithPath: model.vaultPath, isDirectory: true)
    }

    var spaceFile: URL {
        root.appending(path: "space.yaml")
    }

    func spaceText() throws -> String {
        try String(contentsOf: spaceFile, encoding: .utf8)
    }

    func client() throws -> VaultClient {
        try #require(model.client)
    }

    func create(_ type: ObjectType, _ title: String, fields: [Field] = []) async throws -> ObjectDetail {
        let draft = ObjectDraft(objectType: type, title: title, fields: fields, tags: [], body: "")
        let created = try await client().perform { try $0.createObject(draft: draft) }
        await model.refreshSidebar()
        return created
    }

    func object(_ id: String) async throws -> ObjectDetail {
        try await client().perform { try $0.getObject(id: id) }
    }

    func summary(of id: String) async throws -> ObjectSummary {
        let query = ListQuery(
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
        let found = try await client().perform { try $0.listObjects(query: query) }.items
        return try #require(found.first { $0.id == id })
    }

    func fileText(of id: String) async throws -> String {
        let detail = try await object(id)
        let path = try client().workspace.absolutePath(relative: detail.path)
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    func field(labelled label: String, of type: ObjectType) throws -> TypeField {
        try #require(model.fields(for: type).first { $0.label == label })
    }

    func close() {
        if let workspace = model.client?.workspace {
            workspace.stopWatching()
            workspace.unsubscribeAll()
        }
        model.sync.close()
    }

    func remove() {
        close()
        try? FileManager.default.removeItem(at: parent)
    }
}

extension ObjectType {
    static let task = ObjectType(id: "task")
    static let overview = ObjectType(id: "overview")
    static let module = ObjectType(id: "module")
    static let decision = ObjectType(id: "decision")
    static let term = ObjectType(id: "term")
    static let note = ObjectType(id: "note")
}

@MainActor
@Suite(.serialized)
struct NewSpaceFlowTests {
    @Test
    func aProjectSpaceGetsItsTabsFromThePreset() async throws {
        let space = try await PresetSpace.make(.project, named: "App memory")
        defer {
            space.remove()
        }
        let model = space.model
        let preset = presetSpaceDescription(preset: .project, language: systemLanguage())
        #expect(model.typeCatalog.visibleTypes == [.overview, .module, .decision, .term, .task])
        #expect(model.typeCatalog.visibleAppearances.map(\.pluralTitle) == preset.types.compactMap(\.name))
        #expect(model.typeCatalog.appearance(of: .task).symbolName == "checklist")
        #expect(model.typeCatalog.appearance(of: .task).color == .green)
        #expect(!model.typeCatalog.hasPapers)
        #expect(FileManager.default.fileExists(atPath: space.spaceFile.path(percentEncoded: false)))
        #expect(try space.spaceText().contains("preset: project"))
        #expect(space.root.lastPathComponent == "App memory")
        #expect(space.log.all.first == "register App memory \(space.parent.appending(path: "App memory").path(percentEncoded: false))")
        #expect(space.log.all.count == 2)
        #expect(model.listViewMode(for: .task) == .kanban)
    }

    @Test
    func aBlankSpaceHasOneTabOfNotes() async throws {
        let space = try await PresetSpace.make(.blank)
        defer {
            space.remove()
        }
        let model = space.model
        #expect(model.typeCatalog.visibleTypes == [.note])
        #expect(model.typeCatalog.newItemKinds == [.object(.note), .board])
        let created = try await space.create(.note, "First thought")
        #expect(created.path.hasPrefix("Notes/"))
        #expect(model.count(for: .note) == 1)
        #expect(model.count(for: .paper) == 0)
    }

    @Test
    func aResearchSpaceIsCreatedExactlyAsBefore() async throws {
        let space = try await PresetSpace.make(.research, withStarterData: true)
        defer {
            space.remove()
        }
        let model = space.model
        #expect(!FileManager.default.fileExists(atPath: space.spaceFile.path(percentEncoded: false)))
        #expect(model.typeCatalog.visibleTypes == ObjectType.builtIns)
        #expect(model.typeCatalog.isResearchLike)
        #expect(model.count(for: .direction) > 0)
        #expect(model.count(for: .direction) == model.counts.directions)
        #expect(model.spaceStatus?.source == .builtin)
    }

    @Test
    func aProjectSpaceRemembersItsCodeFolder() async throws {
        let code = FileManager.default.temporaryDirectory
            .appending(path: "plec-code-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: code)
        }
        let space = try await PresetSpace.make(.project, projectRoot: code.path(percentEncoded: false))
        defer {
            space.remove()
        }
        let stored = try #require(space.model.spaceStatus?.description.projectRoot)
        let resolved = URL(fileURLWithPath: stored, relativeTo: space.root).standardizedFileURL
        #expect(resolved.resolvingSymlinksInPath().path == code.resolvingSymlinksInPath().path)
        #expect(try space.spaceText().contains("root:"))
    }

    @Test
    func skippingTheCodeFolderLeavesItOut() async throws {
        let space = try await PresetSpace.make(.project, projectRoot: "  ")
        defer {
            space.remove()
        }
        #expect(space.model.spaceStatus?.description.projectRoot == nil)
    }

    @Test
    func everyPresetPreviewsItsTabs() {
        #expect(SpacePresetText.tabs(of: .research).map(\.type) == ObjectType.builtIns)
        #expect(SpacePresetText.tabs(of: .project).map(\.type) == [.overview, .module, .decision, .term, .task])
        #expect(SpacePresetText.tabs(of: .blank).map(\.type) == [.note])
        #expect(SpacePresetText.tabs(of: .project, language: .russian).map(\.pluralTitle).first == "Обзор")
        #expect(Set(SpacePresetText.all.map(SpacePresetText.title)).count == 3)
        #expect(Set(SpacePresetText.all.map(SpacePresetText.summary)).count == 3)
    }
}

@MainActor
@Suite(.serialized)
struct SpaceTabsTests {
    @Test
    func hidingAndReorderingTabsReachTheSidebar() async throws {
        let space = try await PresetSpace.make(.project)
        defer {
            space.remove()
        }
        let model = space.model
        try await model.setTab(.term, hidden: true)
        #expect(model.typeCatalog.visibleTypes == [.overview, .module, .decision, .task])
        #expect(model.typeCatalog.allTypes.contains(.term))
        #expect(try space.spaceText().contains("hidden: true"))

        try await model.moveTabs(fromOffsets: IndexSet(integer: 4), toOffset: 0)
        #expect(model.typeCatalog.visibleTypes == [.task, .overview, .module, .decision])
        try await model.moveTabs(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        #expect(model.typeCatalog.allTypes == [.overview, .task, .module, .decision, .term])

        try await model.setTab(.term, hidden: false)
        #expect(model.typeCatalog.visibleTypes == [.overview, .task, .module, .decision, .term])
        #expect(model.typeCatalog.newItemKinds.first == .object(.overview))
    }

    @Test
    func aHiddenOrRemovedTabLeavesTheSelection() async throws {
        let space = try await PresetSpace.make(.blank)
        defer {
            space.remove()
        }
        let model = space.model
        let added = try await model.addTab(named: "People", singular: "Person", icon: "person", color: .pink)
        model.select(type: added)
        try await model.removeTab(added)
        #expect(!model.typeCatalog.contains(added))
        #expect(model.selection == .home)
    }

    @Test
    func settingsChangesGoThroughTheCore() async throws {
        let space = try await PresetSpace.make(.blank)
        defer {
            space.remove()
        }
        let model = space.model
        let type = try await model.addTab(named: "Tasks", singular: "Task", icon: "checklist", color: .green)
        #expect(type == .task)
        var appearance = model.typeCatalog.appearance(of: .task)
        #expect(appearance.pluralTitle == "Tasks")
        #expect(appearance.singularTitle == "Task")
        #expect(appearance.symbolName == "checklist")
        #expect(appearance.color == .green)
        #expect(model.typeCatalog.visibleTypes == [.note, .task])

        try await model.renameTab(.task, name: "Chores", singular: "Chore")
        try await model.updateTab(.task, TypePatch(icon: "flag", color: .red))
        appearance = model.typeCatalog.appearance(of: .task)
        #expect(appearance.pluralTitle == "Chores")
        #expect(appearance.newItemTitle == String(localized: "New \("Chore")"))
        #expect(appearance.symbolName == "flag")
        #expect(appearance.color == .red)

        try await model.addField(to: .task, label: "Stage", kind: .choice, choices: ["Todo", "Doing", "Done"])
        let stage = try space.field(labelled: "Stage", of: .task)
        #expect(stage.kind == .choice)
        #expect(stage.choices == ["todo", "doing", "done"])
        try await model.setDefaultView(.kanban, for: .task)
        try await model.setKanbanGrouping(stage.name, for: .task)
        #expect(model.defaultListView(for: .task) == .kanban)
        #expect(model.groupingField(for: .task)?.name == stage.name)

        try await model.relabelField(stage.name, of: .task, to: "Phase")
        try await model.setChoices(["later", "now"], ofField: stage.name, in: .task)
        let phase = try space.field(labelled: "Phase", of: .task)
        #expect(phase.name == stage.name)
        #expect(phase.choices == ["later", "now"])
        let text = try space.spaceText()
        #expect(text.contains("Phase"))
        #expect(text.contains("kanban"))

        let created = try await space.create(.task, "Sweep", fields: [Field(name: stage.name, value: .text(value: "now"))])
        try await model.removeField(stage.name, from: .task)
        #expect(model.fields(for: .task).isEmpty)
        #expect(try await space.fileText(of: created.id).contains("\(stage.name): now"))

        await #expect(throws: SpaceEditError.self) {
            try await model.removeTab(.task)
        }
        #expect(model.typeCatalog.contains(.task))
        let removal = TabRemoval(appearance: model.typeCatalog.appearance(of: .task), count: model.count(for: .task))
        #expect(!removal.canRemove)
        #expect(removal.message.contains("1"))

        let empty = try await model.addTab(named: "Places", singular: "Place", icon: "mappin.and.ellipse", color: .teal)
        #expect(TabRemoval(appearance: model.typeCatalog.appearance(of: empty), count: model.count(for: empty)).canRemove)
        try await model.removeTab(empty)
        #expect(!model.typeCatalog.contains(empty))
    }

    @Test
    func builtInTabsKeepTheirLocalizedNamesUntilRenamed() async throws {
        let space = try await PresetSpace.make(.research)
        defer {
            space.remove()
        }
        let model = space.model
        #expect(model.typeCatalog.pluralTitle(of: .paper) == String(localized: "Papers"))
        try await model.renameTab(.paper, name: "Readings", singular: "Reading")
        #expect(model.typeCatalog.pluralTitle(of: .paper) == "Readings")
        #expect(model.typeCatalog.singularTitle(of: .paper) == "Reading")
        #expect(model.typeCatalog.appearance(of: .paper).filterPrompt == String(localized: "Filter \("Readings")"))
        try await model.renameTab(.paper, name: "", singular: "")
        #expect(model.typeCatalog.pluralTitle(of: .paper) == String(localized: "Papers"))
        #expect(model.typeCatalog.appearance(of: .paper).newItemTitle == String(localized: "New Paper"))
        await #expect(throws: SpaceEditError.self) {
            try await model.removeTab(.paper)
        }
    }

    @Test
    func aBrokenSpaceFileShowsItsProblemAndStopsEdits() async throws {
        let space = try await PresetSpace.make(.project)
        defer {
            space.remove()
        }
        let model = space.model
        #expect(model.spaceProblems.isEmpty)
        #expect(model.canEditSpace)
        let good = try space.spaceText()
        try "version: 1\ntypes: [\n".write(to: space.spaceFile, atomically: true, encoding: .utf8)
        await model.reloadSpace()

        #expect(!model.spaceProblems.isEmpty)
        #expect(!model.canEditSpace)
        #expect(model.typeCatalog.visibleTypes == [.overview, .module, .decision, .term, .task])
        await #expect(throws: SpaceEditError.self) {
            _ = try await model.addTab(named: "People", singular: "Person", icon: "person", color: .blue)
        }
        #expect(try space.spaceText() == "version: 1\ntypes: [\n")

        try good.write(to: space.spaceFile, atomically: true, encoding: .utf8)
        await model.reloadSpace()
        #expect(model.spaceProblems.isEmpty)
        #expect(model.canEditSpace)
    }
}

@MainActor
@Suite(.serialized)
struct CustomObjectTests {
    private static let kinds: [(String, FieldKind)] = [
        ("Summary", .text),
        ("Details", .longText),
        ("Estimate", .integer),
        ("Budget", .number),
        ("People", .list),
        ("Mood", .choice),
        ("Due date", .date),
        ("Done", .checkbox),
        ("Website", .url),
    ]

    private func spaceWithEveryKind() async throws -> PresetSpace {
        let space = try await PresetSpace.make(.blank)
        for (label, kind) in Self.kinds {
            try await space.model.addField(
                to: .note,
                label: label,
                kind: kind,
                choices: kind == .choice ? ["calm", "busy"] : []
            )
        }
        return space
    }

    @Test
    func aCustomCardEditsEveryKindOfField() async throws {
        let space = try await spaceWithEveryKind()
        defer {
            space.remove()
        }
        let model = space.model
        let fields = model.fields(for: .note)
        #expect(fields.map(\.label) == Self.kinds.map(\.0))
        #expect(fields.map(\.kind) == Self.kinds.map(\.1))

        await model.createObject(of: .note)
        let id = try #require(model.selectedObjectID)
        let request = try #require(model.newObjectRequest(for: id))
        let editor = ObjectEditorModel(objectID: id, client: try space.client(), registry: OpenEditors())
        editor.begin(request)
        #expect(editor.propertySpecs.map(\.label) == Self.kinds.map(\.0))
        let name = { (label: String) in fields.first { $0.label == label }?.name ?? label }

        editor.title = "Plan the trip"
        editor.setText(name("Summary"), to: "Two days")
        editor.setText(name("Details"), to: "Train there, walk back")
        editor.setInteger(name("Estimate"), to: "3")
        editor.setValue(name("Budget"), to: .number(value: 120.5))
        editor.setList(name("People"), to: ["Ada", "Grace"])
        editor.setChoice(name("Mood"), to: "busy")
        editor.setValue(name("Due date"), to: .date(value: "2026-12-24"))
        editor.setValue(name("Done"), to: .bool(value: true))
        editor.setText(name("Website"), to: "example.org/trip")
        await editor.flush()
        #expect(!editor.isNew)

        let text = try await space.fileText(of: id)
        #expect(text.contains("type: note"))
        #expect(text.contains("\(name("Budget")): 120.5"))
        #expect(text.contains("\(name("Due date")): 2026-12-24"))
        #expect(text.contains("\(name("Done")): true"))
        #expect(text.contains("\(name("Mood")): busy"))
        #expect(text.contains("Ada"))

        let reopened = ObjectEditorModel(objectID: id, client: try space.client(), registry: OpenEditors())
        await reopened.load()
        #expect(reopened.number(name("Budget")) == 120.5)
        #expect(reopened.date(name("Due date")) == "2026-12-24")
        #expect(reopened.isChecked(name("Done")))
        #expect(reopened.integerText(name("Estimate")) == "3")
        #expect(reopened.list(name("People")) == ["Ada", "Grace"])
        #expect(reopened.text(name("Website")) == "example.org/trip")
        #expect(WebLink.url(from: reopened.text(name("Website")))?.absoluteString == "https://example.org/trip")

        reopened.setValue(name("Due date"), to: nil)
        reopened.setValue(name("Done"), to: .bool(value: false))
        await reopened.flush()
        let cleared = try await space.object(id)
        #expect(cleared.fields.value(named: name("Due date")) == nil)
        #expect(cleared.fields.value(named: name("Done")) == .bool(value: false))
    }

    @Test
    func theCardUsesTheSingularNameAndANeutralPlaceholder() async throws {
        let space = try await PresetSpace.make(.blank)
        defer {
            space.remove()
        }
        let appearance = space.model.typeCatalog.appearance(of: .note)
        let singular = appearance.singularTitle
        #expect(appearance.builtin == nil)
        #expect(appearance.namePrompt.contains(singular.lowercased()) || appearance.namePrompt.contains(singular))
        #expect(appearance.bodyGuidance == String(localized: "Write anything here. Type [[ to link another note."))
        #expect(TypeCatalog.research.appearance(of: .concept).bodyGuidance?.contains("[[") == true)
    }

    @Test
    func datesAndLinksAreReadLeniently() {
        #expect(FieldDates.string(from: FieldDates.date(from: "2026-02-28T10:00:00Z") ?? .distantPast) == "2026-02-28")
        #expect(FieldDates.date(from: "2026-02-30") == nil)
        #expect(FieldDates.date(from: nil) == nil)
        #expect(WebLink.url(from: "https://plec.dev")?.host() == "plec.dev")
        #expect(WebLink.url(from: "not a link") == nil)
        #expect(WebLink.url(from: "javascript:alert(1)") == nil)
        #expect(WebLink.url(from: "") == nil)
    }

    @Test
    func aCustomKanbanGroupsByItsOwnChoiceField() async throws {
        let space = try await PresetSpace.make(.project)
        defer {
            space.remove()
        }
        let model = space.model
        try await model.addField(to: .task, label: "Priority", kind: .choice, choices: ["low", "high"])
        try await model.addField(to: .task, label: "Due", kind: .date, choices: [])
        try await model.addField(to: .task, label: "Blocked", kind: .checkbox, choices: [])
        let status = try #require(model.kanbanField(for: .task))
        #expect(status.name == "status")
        #expect(status.choices == ["todo", "doing", "done"])
        let priority = try space.field(labelled: "Priority", of: .task)
        #expect(model.groupableFields(for: .task).map(\.name) == ["status", priority.name])
        model.group(.task, by: priority)
        #expect(model.kanbanField(for: .task) == priority)

        let created = try await space.create(.task, "Write the release notes")
        let summary = try await space.summary(of: created.id)
        let edits = PendingEdits()
        let lane = { (summaries: [ObjectSummary]) in
            KanbanGrouping.lanes(for: summaries, by: priority) { edits.value(of: priority.name, in: $0) }
                .first { $0.items.contains { $0.id == created.id } }
        }
        #expect(lane([summary])?.value == nil)
        let moved = await edits.perform(
            .field(priority.name, KanbanGrouping.fieldValue(forLane: "high", in: priority)),
            on: summary,
            using: model
        )
        #expect(moved.isSaved)
        #expect(lane([summary])?.title == "high")
        #expect(try await space.fileText(of: created.id).contains("\(priority.name): high"))

        let columns = TableColumns.all(for: model.fields(for: .task)).map(\.id)
        #expect(columns.first == "title")
        #expect(columns.contains(TableColumnSpec.fieldID("status")))
        #expect(columns.contains(TableColumnSpec.fieldID(priority.name)))
        let titles = TableColumns.all(for: model.fields(for: .task)).map(\.title)
        #expect(titles.contains("Priority"))
        #expect(titles.contains("Due"))

        let due = try space.field(labelled: "Due", of: .task)
        let blocked = try space.field(labelled: "Blocked", of: .task)
        guard case .set(let typedDate) = FieldInput.parse("2026-12-24", for: due) else {
            Issue.record("the date was not read")
            return
        }
        #expect(await edits.perform(.field(due.name, typedDate), on: summary, using: model).isSaved)
        #expect(await edits.perform(.field(blocked.name, .bool(value: true)), on: summary, using: model).isSaved)
        let saved = try await space.object(created.id)
        #expect(saved.fields.value(named: due.name) == .date(value: "2026-12-24"))
        #expect(saved.fields.value(named: blocked.name) == .bool(value: true))
        let text = try await space.fileText(of: created.id)
        #expect(text.contains("\(due.name): 2026-12-24"))
        #expect(text.contains("\(blocked.name): true"))
        #expect(model.alertMessage == nil)
    }
}

@MainActor
@Suite(.serialized)
struct SpaceCreationAndNavigationTests {
    @Test
    func navigationAcceptsTheTypesOfTheSpace() {
        let stored = ["view": "objects", "type": "task"]
        #expect(NavigationLocation(storedValue: stored) == nil)
        #expect(NavigationLocation(storedValue: stored, knownTypes: [.paper, .task]) == NavigationLocation(selection: .objects(.task)))
        #expect(NavigationLocation(storedValue: ["view": "objects", "type": "Not a type"], knownTypes: [.task]) == nil)
        let location = NavigationLocation(selection: .objects(.task), objectID: "abc")
        #expect(NavigationLocation(storedValue: location.storedValue, knownTypes: [.task]) == location)
    }

    @Test
    func aSpaceReopensOnItsCustomTab() async throws {
        let memory = NavigationMemory(defaults: nil)
        let space = try await PresetSpace.make(.project, memory: memory)
        defer {
            space.remove()
        }
        let created = try await space.create(.decision, "Use plain files")
        space.model.select(type: .decision)
        space.model.selectedObjectID = created.id
        space.model.commitPendingLocation()
        #expect(memory.lastLocation(inSpace: space.model.vaultPath, knownTypes: space.model.typeCatalog.allTypes)?.selection == .objects(.decision))
        #expect(memory.lastLocation(inSpace: space.model.vaultPath) == nil)

        let reopened = AppModel(navigationMemory: memory, listViews: ListViewMemory(defaults: nil))
        defer {
            reopened.client?.workspace.stopWatching()
            reopened.client?.workspace.unsubscribeAll()
            reopened.sync.close()
        }
        await reopened.openVault(at: space.model.vaultPath)
        #expect(reopened.selection == .objects(.decision))
        #expect(reopened.selectedObjectID == created.id)

        reopened.select(type: .module)
        reopened.commitPendingLocation()
        try await reopened.removeTab(.module)
        await reopened.openVault(at: space.model.vaultPath)
        #expect(reopened.selection == .home)
    }

    @Test
    func creationOffersTheTabsOfTheSpace() async throws {
        let space = try await PresetSpace.make(.project)
        defer {
            space.remove()
        }
        let catalog = space.model.typeCatalog
        let results = QuickOpenSearch.results(query: "Ship it", recent: [], found: [], creatable: catalog.newItemKinds)
        #expect(results.map(\.id) == [
            "create:overview:Ship it",
            "create:module:Ship it",
            "create:decision:Ship it",
            "create:term:Ship it",
            "create:task:Ship it",
            "create:board:Ship it",
        ])
        let title = NewItemKind.object(.task).createTitle(named: "Ship it", in: catalog)
        #expect(title.contains("Ship it"))
        #expect(title.contains(catalog.pluralTitle(of: .task)))
        #expect(catalog.creatableTypes == [.overview, .module, .decision, .term, .task])
        #expect(TypeCatalog.research.creatableTypes.last == .paper)

        await space.model.create(.object(.task), named: "Ship it")
        let id = try #require(space.model.selectedObjectID)
        #expect(space.model.selection == .objects(.task))
        #expect(try await space.object(id).objectType == .task)

        let payload = ObjectDragPayload(id: id, path: "Tasks/Ship it.md", title: "Ship it", objectType: .task, preview: "")
        let decoded = try JSONDecoder().decode(ObjectDragPayload.self, from: JSONEncoder().encode(payload))
        #expect(decoded.objectType == .task)
    }

    @Test
    func captureWritesIntoTheSpaceOwnNotes() async throws {
        let blank = try await PresetSpace.make(.blank)
        defer {
            blank.remove()
        }
        let workspace = try blank.client().workspace
        #expect(CaptureWriter.noteType(in: workspace) == .note)
        let intent = try #require(CaptureIntent.parse("Buy stamps"))
        let saved = try CaptureWriter.save(intent, in: workspace)
        #expect(saved.objectType == ObjectType.note)
        #expect(!CaptureWriter.hasPapers(in: workspace))
        let link = try #require(CaptureIntent.parse("https://arxiv.org/abs/2401.00001"))
        #expect(link.paperSource == .arxiv)
        let kept = try CaptureWriter.save(link, in: workspace) { _, _ in
            throw CaptureError(message: "nothing is imported into a space without papers")
        }
        #expect(kept.objectType == ObjectType.note)
        #expect(kept.title.contains("2401.00001"))
        let research = try await PresetSpace.make(.research)
        defer {
            research.remove()
        }
        #expect(CaptureWriter.noteType(in: try research.client().workspace) == .idea)
        #expect(CaptureWriter.hasPapers(in: try research.client().workspace))
    }
}
