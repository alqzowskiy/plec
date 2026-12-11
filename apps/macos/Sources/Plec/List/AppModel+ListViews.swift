import Foundation
import PlecCore

extension AppModel {
    func typeDefinition(for type: ObjectType) -> TypeDefinition? {
        spaceTypes.first { $0.id == type }
    }

    func fields(for type: ObjectType) -> [TypeField] {
        guard let definition = typeDefinition(for: type) else {
            return fieldSpecs(objectType: type).map(TypeField.init(builtIn:))
        }
        return definition.fields.map(TypeField.init(definition:))
    }

    func defaultListView(for type: ObjectType) -> ListViewMode {
        switch typeDefinition(for: type)?.view {
        case .table: .table
        case .kanban: .kanban
        default: .list
        }
    }

    func groupingField(for type: ObjectType) -> TypeField? {
        let groupable = fields(for: type).filter(KanbanGrouping.canGroup(by:))
        if let named = typeDefinition(for: type)?.kanbanField,
            let field = groupable.first(where: { $0.name == named })
        {
            return field
        }
        return groupable.first
    }

    func groupableFields(for type: ObjectType) -> [TypeField] {
        fields(for: type).filter(KanbanGrouping.canGroup(by:))
    }

    func kanbanField(for type: ObjectType) -> TypeField? {
        let chosen = listViews.settings(inSpace: vaultPath, type: type).groupBy
        return groupableFields(for: type).first { $0.name == chosen } ?? groupingField(for: type)
    }

    func group(_ type: ObjectType, by field: TypeField) {
        listViews.update(inSpace: vaultPath, type: type) { $0.groupBy = field.name }
    }

    func canShow(_ mode: ListViewMode, for type: ObjectType) -> Bool {
        mode != .kanban || groupingField(for: type) != nil
    }

    func listViewMode(for type: ObjectType) -> ListViewMode {
        let wanted = listViews.settings(inSpace: vaultPath, type: type).mode ?? defaultListView(for: type)
        return canShow(wanted, for: type) ? wanted : .list
    }

    func showList(as mode: ListViewMode, for type: ObjectType) {
        guard canShow(mode, for: type) else {
            return
        }
        listViews.update(inSpace: vaultPath, type: type) { $0.mode = mode }
    }

    var wideListMode: ListViewMode? {
        guard case .objects(let type) = selection else {
            return nil
        }
        let mode = listViewMode(for: type)
        return mode == .list ? nil : mode
    }

    func apply(
        _ edit: ObjectEdit,
        to summary: ObjectSummary,
        expectedRevision: String? = nil,
        editors: OpenEditors = .shared
    ) async -> EditOutcome {
        let open = editors.editors.first { $0.objectID == summary.id && $0.detail != nil && !$0.isNew }
        if let open {
            return await apply(edit, through: open)
        }
        guard let client else {
            return .failed
        }
        let objectID = summary.id
        let revision = expectedRevision ?? summary.revision
        let patch = edit.patch
        do {
            let saved = try await client.perform {
                try $0.updateObject(id: objectID, patch: patch, expectedRevision: revision)
            }
            return .saved(revision: saved.revision)
        } catch let failure as PlecFailure where failure.isRevisionConflict {
            alertMessage = String(
                localized: "“\(summary.title)” was changed elsewhere, so this change was not saved. The list now shows the latest version."
            )
            return .conflict
        } catch {
            alertMessage = describe(error)
            return .failed
        }
    }

    private func apply(_ edit: ObjectEdit, through editor: ObjectEditorModel) async -> EditOutcome {
        switch edit {
        case .field(let name, let value):
            editor.fields[name] = value
        case .tags(let tags):
            editor.tags = tags
        }
        await editor.flush()
        if editor.hasConflict {
            return .conflict
        }
        if editor.actionFailure != nil {
            return .failed
        }
        return .saved(revision: editor.detail?.revision ?? "")
    }
}

nonisolated extension TypeField {
    static let attachmentNames: Set<String> = ["pdf"]

    init(builtIn spec: FieldSpec) {
        self.init(
            name: spec.name,
            label: DisplayText.fieldName(spec.name),
            kind: spec.kind,
            choices: spec.choices,
            choiceLabels: Dictionary(spec.choices.map { ($0, DisplayText.choice($0)) }) { first, _ in first },
            defaultChoice: spec.defaultChoice,
            placement: spec.placement,
            isAttachment: Self.attachmentNames.contains(spec.name),
            isBuiltin: true
        )
    }

    init(definition: FieldDefinition) {
        let label = definition.builtin ? DisplayText.fieldName(definition.name) : definition.displayLabel
        let choiceLabels = Dictionary(
            definition.choices.map { ($0, definition.builtin ? DisplayText.choice($0) : $0) }
        ) { first, _ in first }
        self.init(
            name: definition.name,
            label: label,
            kind: definition.kind,
            choices: definition.choices,
            choiceLabels: choiceLabels,
            defaultChoice: definition.defaultChoice,
            placement: definition.placement,
            isAttachment: definition.builtin && Self.attachmentNames.contains(definition.name),
            isBuiltin: definition.builtin
        )
    }
}

nonisolated enum ObjectEdit: Equatable, Sendable {
    case field(String, FieldValue?)
    case tags([String])

    var patch: ObjectPatch {
        switch self {
        case .field(let name, let value?):
            ObjectPatch(
                title: nil,
                changedFields: [Field(name: name, value: value)],
                clearedFields: [],
                tags: nil,
                body: nil
            )
        case .field(let name, nil):
            ObjectPatch(title: nil, changedFields: [], clearedFields: [name], tags: nil, body: nil)
        case .tags(let tags):
            ObjectPatch(title: nil, changedFields: [], clearedFields: [], tags: tags, body: nil)
        }
    }
}

nonisolated enum EditOutcome: Equatable, Sendable {
    case saved(revision: String)
    case conflict
    case failed

    var isSaved: Bool {
        if case .saved = self {
            return true
        }
        return false
    }
}
