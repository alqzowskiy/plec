import Foundation
import PlecCore

nonisolated struct SpaceEditError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? {
        message
    }
}

extension AppModel {
    var spaceProblems: [String] {
        spaceStatus?.problems ?? []
    }

    var canEditSpace: Bool {
        guard client != nil, let source = spaceStatus?.source else {
            return false
        }
        return source == .builtin || source == .file
    }

    func reloadSpace() async {
        guard let client else {
            return
        }
        do {
            _ = try await client.perform { try $0.reloadSpace() }
        } catch {
            alertMessage = describe(error)
        }
        await refreshSidebar()
    }

    @discardableResult
    func editSpace<Value: Sendable>(
        _ work: @Sendable @escaping (Workspace) throws -> Value
    ) async throws -> Value {
        guard let client else {
            throw SpaceEditError(message: String(localized: "No space is open."))
        }
        do {
            let value = try await client.perform(work)
            await refreshSidebar()
            return value
        } catch {
            await refreshSidebar()
            throw SpaceEditError(message: describe(error))
        }
    }

    func addTab(named name: String, singular: String, icon: String, color: TypeColor) async throws -> ObjectType {
        let draft = TypeDraft(name: name, singular: singular, icon: icon, color: color)
        let created = try await editSpace { try $0.addType(draft: draft) }
        return created.id
    }

    func updateTab(_ type: ObjectType, _ patch: TypePatch) async throws {
        try await editSpace { try $0.updateType(objectType: type, patch: patch) }
    }

    func renameTab(_ type: ObjectType, name: String, singular: String) async throws {
        try await updateTab(type, TypePatch(name: name, singular: singular))
    }

    func setTab(_ type: ObjectType, hidden: Bool) async throws {
        try await updateTab(type, TypePatch(hidden: hidden))
    }

    func moveTab(_ type: ObjectType, to position: Int) async throws {
        let target = UInt32(max(position, 0))
        try await editSpace { try $0.moveType(objectType: type, position: target) }
    }

    func moveTabs(fromOffsets source: IndexSet, toOffset destination: Int) async throws {
        let types = typeCatalog.allTypes
        guard let from = source.first, source.count == 1, types.indices.contains(from) else {
            return
        }
        let position = destination > from ? destination - 1 : destination
        guard position != from else {
            return
        }
        try await moveTab(types[from], to: position)
    }

    func removeTab(_ type: ObjectType) async throws {
        try await editSpace { try $0.removeType(objectType: type) }
    }

    func setDefaultView(_ view: TypeView, for type: ObjectType) async throws {
        try await updateTab(type, TypePatch(view: view))
    }

    func setKanbanGrouping(_ fieldName: String?, for type: ObjectType) async throws {
        try await updateTab(type, TypePatch(groupBy: fieldName ?? ""))
    }

    func addField(to type: ObjectType, label: String, kind: FieldKind, choices: [String]) async throws {
        let draft = FieldDraft(label: label, kind: kind, choices: kind == .choice ? choices : [])
        try await editSpace { try $0.addField(objectType: type, draft: draft) }
    }

    func relabelField(_ name: String, of type: ObjectType, to label: String) async throws {
        let patch = FieldPatch(label: label)
        try await editSpace { try $0.updateField(objectType: type, name: name, patch: patch) }
    }

    func setChoices(_ choices: [String], ofField name: String, in type: ObjectType) async throws {
        let patch = FieldPatch(choices: choices)
        try await editSpace { try $0.updateField(objectType: type, name: name, patch: patch) }
    }

    func removeField(_ name: String, from type: ObjectType) async throws {
        try await editSpace { try $0.removeField(objectType: type, name: name) }
    }
}
