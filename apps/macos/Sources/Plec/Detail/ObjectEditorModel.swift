import Foundation
import Observation
import PlecCore

@Observable
final class ObjectEditorModel {
    enum LeavingOutcome: Equatable {
        case nothingPending
        case saved
        case keptAsCopy(title: String, reason: String?)
        case failed(String)

        var failureMessage: String? {
            if case .failed(let message) = self {
                return message
            }
            return nil
        }
    }

    let objectID: String
    private let client: VaultClient
    private let registry: OpenEditors

    private(set) var detail: ObjectDetail?
    private(set) var specs: [TypeField] = []
    private(set) var loadFailure: String?
    private(set) var hasConflict = false
    private(set) var isNew = false
    var actionFailure: String?

    @ObservationIgnored var onLocalEdit: (() -> Void)?
    @ObservationIgnored var onCreated: ((String) -> Void)?
    @ObservationIgnored var onDiscarded: ((String) -> Void)?
    @ObservationIgnored private var newObjectRequest: NewObjectRequest?

    var title = "" {
        didSet {
            if oldValue != title, !isAdoptingRemoteState {
                onLocalEdit?()
            }
        }
    }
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
    private var saveWaiters: [CheckedContinuation<Void, Never>] = []
    private var pendingSave: Task<Void, Never>?
    private static let saveDelay = Duration.milliseconds(500)

    init(objectID: String, client: VaultClient, registry: OpenEditors = .shared) {
        self.objectID = objectID
        self.client = client
        self.registry = registry
    }

    func load() async {
        do {
            let objectID = objectID
            let (loaded, fields) = try await client.perform { workspace in
                let detail = try workspace.getObject(id: objectID)
                return (detail, Self.fields(of: detail.objectType, in: workspace))
            }
            specs = fields
            adopt(loaded)
            registry.register(self)
        } catch {
            loadFailure = describe(error)
        }
    }

    nonisolated static func fields(of type: ObjectType, in workspace: Workspace) -> [TypeField] {
        if let definition = workspace.typeDefinition(objectType: type) {
            return definition.fields.map(TypeField.init(definition:))
        }
        return fieldSpecs(objectType: type).map(TypeField.init(builtIn:))
    }

    func begin(_ request: NewObjectRequest) {
        newObjectRequest = request
        isNew = true
        specs = request.fields
        let defaults = specs.compactMap { spec in
            spec.defaultChoice.map { Field(name: spec.name, value: .text(value: $0)) }
        }
        adopt(
            ObjectDetail(
                id: objectID,
                objectType: request.objectType,
                title: "",
                path: "",
                revision: "",
                created: "",
                updated: "",
                tags: [],
                fields: defaults,
                body: "",
                relations: [],
                links: [],
                backlinks: [],
                boards: []
            )
        )
        registry.register(self)
    }

    var needsSaving: Bool {
        isSaving || (newObjectRequest?.isCancelled != true && hasUnsavedEdits)
    }

    var propertySpecs: [TypeField] {
        let saved = Set(detail?.fields.map(\.name) ?? [])
        return specs.filter { spec in
            switch spec.placement {
            case .property: true
            case .whenSet: fields[spec.name] != nil || saved.contains(spec.name)
            case .body: false
            }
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
        bodyText = presentedBody(of: remote)
        tags = remote.tags
        fields = presentedFields(of: remote)
        isAdoptingRemoteState = false
        hasConflict = false
    }

    private var namesFoldedIntoBody: [String] {
        specs.filter { $0.placement == .body }.map(\.name)
    }

    private func presentedBody(of detail: ObjectDetail) -> String {
        namesFoldedIntoBody.reversed().reduce(detail.body) { body, name in
            guard case .text(let lead) = detail.fields.value(named: name) else {
                return body
            }
            return foldIntoBody(lead: lead, body: body)
        }
    }

    private func presentedFields(of detail: ObjectDetail) -> [String: FieldValue] {
        let folded = Set(namesFoldedIntoBody)
        let shown = detail.fields.filter { !folded.contains($0.name) }
        return Dictionary(shown.map { ($0.name, $0.value) }) { first, _ in first }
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
        let saved = presentedFields(of: detail)
        let changedFields = fields.compactMap { name, value in
            saved[name] == value ? nil : Field(name: name, value: value)
        }
        var clearedFields = saved.keys.filter { fields[$0] == nil }
        let bodyChanged =
            Self.withoutTrailingNewlines(bodyText)
            != Self.withoutTrailingNewlines(presentedBody(of: detail))
        if bodyChanged {
            clearedFields += namesFoldedIntoBody.filter { detail.fields.value(named: $0) != nil }
        }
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
        onLocalEdit?()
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
        await waitForSaveInFlight()
        if isNew {
            await createNewObject(leaving: true)
        }
        await save(includingTitle: true)
    }

    func saveBeforeLeaving() async -> LeavingOutcome {
        pendingSave?.cancel()
        await waitForSaveInFlight()
        var createdNow = false
        if isNew {
            guard newObjectRequest?.isCancelled != true, newObjectTitle(leaving: true) != nil else {
                discardNewObject()
                return .nothingPending
            }
            actionFailure = nil
            await createNewObject(leaving: true)
            if isNew {
                return .failed(unsavedMessage(reason: actionFailure))
            }
            createdNow = true
        }
        guard detail != nil, hasUnsavedEdits else {
            return createdNow ? .saved : .nothingPending
        }
        var failure: String?
        var attempts = 0
        while !hasConflict, hasUnsavedEdits, failure == nil, attempts < 3 {
            attempts += 1
            actionFailure = nil
            await save(includingTitle: true)
            failure = actionFailure
        }
        pendingSave?.cancel()
        if !hasUnsavedEdits {
            return .saved
        }
        let reason = hasConflict ? nil : failure
        do {
            let copy = try await keepEditsAsCopy()
            return .keptAsCopy(title: copy.title, reason: reason)
        } catch {
            return .failed(unsavedMessage(reason: reason ?? describe(error)))
        }
    }

    private var displayedTitle: String {
        let edited = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !edited.isEmpty {
            return edited
        }
        if let saved = detail?.title, !saved.isEmpty {
            return saved
        }
        return DraftTitle.fromBody(bodyText, requiresFinishedLine: false) ?? ""
    }

    private func unsavedMessage(reason: String?) -> String {
        let name = displayedTitle
        let explanation = String(localized: "Your changes to “\(name)” could not be saved.")
        guard let reason, !reason.isEmpty else {
            return explanation
        }
        return explanation + " " + reason
    }

    private func keepEditsAsCopy() async throws -> ObjectDetail {
        let objectType = detail?.objectType ?? .idea
        let draft = ObjectDraft(
            objectType: objectType,
            title: String(localized: "\(displayedTitle) (my version)"),
            fields: fields.map { Field(name: $0.key, value: $0.value) }.sorted { $0.name < $1.name },
            tags: tags,
            body: bodyText
        )
        let copy = try await client.perform { try $0.createObject(draft: draft) }
        if let latest = try? await fetch() {
            adopt(latest)
        } else {
            adopt(copy)
        }
        return copy
    }

    private func waitForSaveInFlight() async {
        while isSaving {
            await withCheckedContinuation { continuation in
                saveWaiters.append(continuation)
            }
        }
    }

    private func finishSaving() {
        isSaving = false
        let waiters = saveWaiters
        saveWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private var typedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func newObjectTitle(leaving: Bool) -> String? {
        if !typedTitle.isEmpty {
            return typedTitle
        }
        return DraftTitle.fromBody(bodyText, requiresFinishedLine: !leaving)
    }

    private func discardNewObject() {
        pendingSave?.cancel()
        newObjectRequest?.cancel()
        onDiscarded?(objectID)
    }

    private func createNewObject(leaving: Bool) async {
        guard isNew, !isSaving, newObjectRequest?.isCancelled != true, let detail,
            let newTitle = newObjectTitle(leaving: leaving)
        else {
            return
        }
        isSaving = true
        let objectID = objectID
        let draft = ObjectDraft(
            objectType: detail.objectType,
            title: newTitle,
            fields: fields.map { Field(name: $0.key, value: $0.value) }.sorted { $0.name < $1.name },
            tags: tags,
            body: bodyText
        )
        do {
            let created = try await client.perform { try $0.createObjectWithId(id: objectID, draft: draft) }
            isNew = false
            newObjectRequest = nil
            self.detail = created
            isAdoptingRemoteState = true
            title = created.title
            isAdoptingRemoteState = false
            finishSaving()
            onCreated?(objectID)
            if makePatch(includingTitle: false) != nil {
                scheduleSaveIfEdited(true)
            }
        } catch {
            actionFailure = describe(error)
            finishSaving()
        }
    }

    private func save(includingTitle: Bool, overriding revision: String? = nil) async {
        if isNew {
            await createNewObject(leaving: false)
            return
        }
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
            finishSaving()
            if makePatch(includingTitle: false) != nil {
                scheduleSaveIfEdited(true)
            }
        } catch let failure as PlecFailure where failure.isRevisionConflict {
            if let latest = try? await fetch(), absorbsAttachmentChange(latest) {
                finishSaving()
                await save(includingTitle: includingTitle)
                return
            }
            hasConflict = true
            finishSaving()
        } catch {
            actionFailure = describe(error)
            finishSaving()
        }
    }

    func remoteMayHaveChanged() async {
        guard !isSaving, let current = detail else {
            return
        }
        let objectType = current.objectType
        let fetched = try? await client.perform { workspace in
            Self.fields(of: objectType, in: workspace)
        }
        if let fetched, fetched != specs {
            specs = fetched
        }
        guard !isNew, let latest = try? await fetch() else {
            return
        }
        if latest.revision == current.revision {
            detail = latest
        } else if hasUnsavedEdits {
            if !absorbsAttachmentChange(latest) {
                hasConflict = true
            }
        } else {
            adopt(latest)
        }
    }

    private static let attachmentFields: Set<String> = ["pdf"]

    private func absorbsAttachmentChange(_ latest: ObjectDetail) -> Bool {
        guard let base = detail, latest.id == base.id, latest.title == base.title, latest.tags == base.tags,
            latest.relations == base.relations,
            Self.withoutTrailingNewlines(latest.body) == Self.withoutTrailingNewlines(base.body)
        else {
            return false
        }
        let before = Dictionary(base.fields.map { ($0.name, $0.value) }) { first, _ in first }
        let after = Dictionary(latest.fields.map { ($0.name, $0.value) }) { first, _ in first }
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        guard changed.isSubset(of: Self.attachmentFields) else {
            return false
        }
        isAdoptingRemoteState = true
        detail = latest
        for name in changed {
            fields[name] = after[name]
        }
        isAdoptingRemoteState = false
        return true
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

    func setValue(_ name: String, to value: FieldValue?) {
        fields[name] = value
    }

    func number(_ name: String) -> Double? {
        switch fields[name] {
        case .number(let value): value
        case .integer(let value): Double(value)
        case .text(let value): Double(value.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    func date(_ name: String) -> String? {
        switch fields[name] {
        case .date(let value): FieldInput.isoDate(value)
        case .text(let value): FieldInput.isoDate(value)
        default: nil
        }
    }

    func isChecked(_ name: String) -> Bool {
        switch fields[name] {
        case .bool(let value): value
        case .text(let value): ["yes", "true", "on", "1"].contains(value.lowercased())
        default: false
        }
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

    func fileUnderNewDirection(named name: String) async {
        let title = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !title.isEmpty, !list("directions").contains(where: { TokenSuggestions.same($0, title) }) else {
            return
        }
        let draft = ObjectDraft(objectType: .direction, title: title, fields: [], tags: [], body: "")
        do {
            let created = try await client.perform { try $0.createObject(draft: draft) }
            let current = list("directions")
            if !current.contains(where: { TokenSuggestions.same($0, created.title) }) {
                setList("directions", to: current + [created.title])
            }
        } catch {
            actionFailure = describe(error)
        }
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

    func setRelation(to targetID: String, as type: RelationType?) async {
        let existing = detail?.relations.filter { $0.targetId == targetID }.map(\.relationType) ?? []
        if let type, existing == [type] {
            return
        }
        if type == nil, existing.isEmpty {
            return
        }
        await flush()
        let objectID = objectID
        do {
            var updated: ObjectDetail?
            if !existing.isEmpty {
                updated = try await client.perform {
                    try $0.unlinkObjects(sourceId: objectID, targetId: targetID, relationType: nil)
                }
            }
            if let type {
                updated = try await client.perform {
                    try $0.linkObjects(sourceId: objectID, targetId: targetID, relationType: type)
                }
            }
            if let updated {
                detail = updated
            }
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

    func attachPDF(from file: URL) async {
        let objectID = objectID
        let name = file.lastPathComponent
        do {
            let bytes = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: file, options: .mappedIfSafe)
            }.value
            _ = try await client.perform { try $0.attachPdf(id: objectID, suggestedName: name, bytes: bytes) }
            await remoteMayHaveChanged()
        } catch {
            actionFailure = describe(error)
        }
    }

    func attachmentURL() -> URL? {
        let relative = text("pdf")
        guard !relative.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: client.workspace.absolutePath(relative: relative))
    }
}
