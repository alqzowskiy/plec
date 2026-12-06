import Foundation
import Observation
import PluraCore

@Observable
final class ObjectEditorModel {
    let objectID: String
    private let client: VaultClient

    private(set) var detail: ObjectDetail?
    private(set) var specs: [FieldSpec] = []
    private(set) var loadFailure: String?
    private(set) var hasConflict = false
    private(set) var isDownloadingPDF = false
    var actionFailure: String?

    var title = ""
    var bodyText = "" {
        didSet {
            scheduleSaveIfEdited(oldValue != bodyText)
        }
    }
    var tags: [String] = [] {
        didSet {
            scheduleSaveIfEdited(oldValue != tags)
        }
    }
    var fields: [String: FieldValue] = [:] {
        didSet {
            scheduleSaveIfEdited(oldValue != fields)
        }
    }

    private var isAdoptingRemoteState = false
    private var isSaving = false
    private var pendingSave: Task<Void, Never>?
    private static let saveDelay = Duration.milliseconds(500)

    init(objectID: String, client: VaultClient) {
        self.objectID = objectID
        self.client = client
    }

    func load() async {
        do {
            let loaded = try await fetch()
            specs = fieldSpecs(objectType: loaded.objectType)
            adopt(loaded)
        } catch {
            loadFailure = describe(error)
        }
    }

    private func fetch() async throws -> ObjectDetail {
        let objectID = objectID
        return try await client.perform { try $0.getObject(id: objectID) }
    }

    private func adopt(_ remote: ObjectDetail) {
        isAdoptingRemoteState = true
        detail = remote
        title = remote.title
        bodyText = remote.body
        tags = remote.tags
        fields = Dictionary(remote.fields.map { ($0.name, $0.value) }) { first, _ in first }
        isAdoptingRemoteState = false
        hasConflict = false
    }

    private static func withoutTrailingNewlines(_ text: String) -> String {
        var trimmed = Substring(text)
        while trimmed.last?.isNewline == true {
            trimmed = trimmed.dropLast()
        }
        return String(trimmed)
    }

    private func makePatch(includingTitle: Bool) -> ObjectPatch? {
        guard let detail else {
            return nil
        }
        let saved = Dictionary(detail.fields.map { ($0.name, $0.value) }) { first, _ in first }
        let changedFields = fields.compactMap { name, value in
            saved[name] == value ? nil : Field(name: name, value: value)
        }
        let clearedFields = saved.keys.filter { fields[$0] == nil }
        let bodyChanged =
            Self.withoutTrailingNewlines(bodyText) != Self.withoutTrailingNewlines(detail.body)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleChanged = includingTitle && !cleanTitle.isEmpty && cleanTitle != detail.title
        let patch = ObjectPatch(
            title: titleChanged ? cleanTitle : nil,
            changedFields: changedFields.sorted { $0.name < $1.name },
            clearedFields: clearedFields.sorted(),
            tags: tags == detail.tags ? nil : tags,
            body: bodyChanged ? bodyText : nil
        )
        let isEmpty =
            patch.title == nil && patch.changedFields.isEmpty && patch.clearedFields.isEmpty
            && patch.tags == nil && patch.body == nil
        return isEmpty ? nil : patch
    }

    var hasUnsavedEdits: Bool {
        makePatch(includingTitle: true) != nil
    }

    private func scheduleSaveIfEdited(_ edited: Bool) {
        guard edited, !isAdoptingRemoteState else {
            return
        }
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else {
                return
            }
            await self?.save(includingTitle: false)
        }
    }

    func commitTitle() async {
        await save(includingTitle: true)
        if let detail, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = detail.title
        }
    }

    func flush() async {
        pendingSave?.cancel()
        await save(includingTitle: true)
    }

    private func save(includingTitle: Bool, overriding revision: String? = nil) async {
        guard !isSaving, !hasConflict || revision != nil, let detail,
            let patch = makePatch(includingTitle: includingTitle)
        else {
            return
        }
        isSaving = true
        let objectID = objectID
        let expectedRevision = revision ?? detail.revision
        do {
            let saved = try await client.perform {
                try $0.updateObject(id: objectID, patch: patch, expectedRevision: expectedRevision)
            }
            self.detail = saved
            if patch.title != nil {
                isAdoptingRemoteState = true
                title = saved.title
                isAdoptingRemoteState = false
            }
            hasConflict = false
            isSaving = false
            if makePatch(includingTitle: false) != nil {
                scheduleSaveIfEdited(true)
            }
        } catch let failure as PluraFailure where failure.isRevisionConflict {
            isSaving = false
            hasConflict = true
        } catch {
            isSaving = false
            actionFailure = describe(error)
        }
    }

    func remoteMayHaveChanged() async {
        guard !isSaving, let current = detail, let latest = try? await fetch() else {
            return
        }
        if latest.revision == current.revision {
            detail = latest
        } else if hasUnsavedEdits {
            hasConflict = true
        } else {
            adopt(latest)
        }
    }

    func keepMyVersion() async {
        guard let latest = try? await fetch() else {
            return
        }
        await save(includingTitle: true, overriding: latest.revision)
    }

    func useOtherVersion() async {
        if let latest = try? await fetch() {
            adopt(latest)
        }
    }

    func setChoice(_ name: String, to value: String?) {
        if let value {
            fields[name] = .text(value: value)
        } else {
            fields[name] = nil
        }
    }

    func setText(_ name: String, to value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        fields[name] = trimmed.isEmpty ? nil : .text(value: value)
    }

    func setInteger(_ name: String, to value: String) {
        let digits = value.filter(\.isNumber)
        fields[name] = Int64(digits).map { .integer(value: $0) }
    }

    func setList(_ name: String, to values: [String]) {
        fields[name] = values.isEmpty ? nil : .list(values: values)
    }

    func text(_ name: String) -> String {
        if case .text(let value) = fields[name] {
            return value
        }
        return ""
    }

    func integerText(_ name: String) -> String {
        if case .integer(let value) = fields[name] {
            return String(value)
        }
        return ""
    }

    func list(_ name: String) -> [String] {
        if case .list(let values) = fields[name] {
            return values
        }
        return []
    }

    func addRelation(to targetID: String, type: RelationType) async {
        await flush()
        let objectID = objectID
        do {
            let updated = try await client.perform {
                try $0.linkObjects(sourceId: objectID, targetId: targetID, relationType: type)
            }
            detail = updated
        } catch {
            actionFailure = describe(error)
        }
    }

    func removeRelation(_ relation: RelationView) async {
        await flush()
        let objectID = objectID
        do {
            let updated = try await client.perform {
                try $0.unlinkObjects(
                    sourceId: objectID,
                    targetId: relation.targetId,
                    relationType: relation.relationType
                )
            }
            detail = updated
        } catch {
            actionFailure = describe(error)
        }
    }

    func downloadPDF() async {
        await flush()
        isDownloadingPDF = true
        let objectID = objectID
        do {
            let updated = try await client.perform { try $0.downloadPdf(id: objectID) }
            adopt(updated)
        } catch {
            actionFailure = describe(error)
        }
        isDownloadingPDF = false
    }

    func attachmentURL() -> URL? {
        let relative = text("pdf")
        guard !relative.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: client.workspace.absolutePath(relative: relative))
    }
}
