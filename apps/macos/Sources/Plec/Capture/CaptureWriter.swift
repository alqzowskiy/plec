import Foundation
import PlecCore

nonisolated struct CaptureResult: Equatable, Sendable {
    let id: String
    let objectType: ObjectType
    let title: String
    let isNew: Bool
}

nonisolated struct CaptureError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? {
        message
    }
}

nonisolated enum CaptureWriter {
    typealias Importer = @Sendable (Workspace, String) throws -> ImportOutcome

    static let coreImporter: Importer = { workspace, reference in
        try workspace.importReference(reference: reference)
    }

    static let inboxLimit: UInt32 = 200

    static func save(
        _ intent: CaptureIntent,
        in workspace: Workspace,
        importer: Importer = coreImporter
    ) throws -> CaptureResult {
        switch intent.kind {
        case .idea(let title, let body):
            return try saveNote(title: title, body: body, tags: intent.tags, in: workspace)
        case .paper(let reference) where !hasPapers(in: workspace):
            return try saveNote(title: reference, body: "", tags: intent.tags, in: workspace)
        case .paper(let reference):
            let outcome = try importer(workspace, reference)
            var detail = outcome.object
            let merged = CaptureIntent.uniqueTags(detail.tags + intent.tags)
            if merged != detail.tags {
                detail = try workspace.updateObject(
                    id: detail.id,
                    patch: tagPatch(merged),
                    expectedRevision: detail.revision
                )
            }
            return CaptureResult(
                id: detail.id,
                objectType: detail.objectType,
                title: detail.title,
                isNew: outcome.created
            )
        }
    }

    private static func saveNote(
        title: String,
        body: String,
        tags: [String],
        in workspace: Workspace
    ) throws -> CaptureResult {
        let target = noteType(in: workspace)
        let draft = ObjectDraft(
            objectType: target,
            title: title,
            fields: target == .idea ? [Field(name: "status", value: .text(value: "raw"))] : [],
            tags: tags,
            body: body
        )
        let created = try workspace.createObject(draft: draft)
        return CaptureResult(id: created.id, objectType: created.objectType, title: created.title, isNew: true)
    }

    static func hasPapers(in workspace: Workspace) -> Bool {
        workspace.typeDefinitions().contains { $0.id == .paper && !$0.hidden }
    }

    static func noteType(in workspace: Workspace) -> ObjectType {
        let definitions = workspace.typeDefinitions().filter { !$0.hidden }
        if definitions.contains(where: { $0.id == .idea }) {
            return .idea
        }
        return definitions.first { $0.id != .paper }?.id ?? .idea
    }

    static func save(
        _ intent: CaptureIntent,
        toSpaceAt path: String,
        importer: Importer = coreImporter
    ) throws -> CaptureResult {
        let workspace = try openForWriting(at: path)
        defer {
            workspace.stopWatching()
            workspace.unsubscribeAll()
        }
        return try save(intent, in: workspace, importer: importer)
    }

    static func openForWriting(at path: String) throws -> Workspace {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CaptureError(message: CaptureStrings.Errors.missingFolder)
        }
        return try Workspace.open(path: path, language: systemLanguage(), seedsStarterData: false)
    }

    static func removeInboxTag(from id: String, in workspace: Workspace) throws {
        let detail = try workspace.getObject(id: id)
        let remaining = detail.tags.filter { $0.lowercased() != CaptureIntent.inboxTag }
        guard remaining.count != detail.tags.count else {
            return
        }
        _ = try workspace.updateObject(
            id: id,
            patch: tagPatch(remaining),
            expectedRevision: detail.revision
        )
    }

    static func inbox(in workspace: Workspace, limit: UInt32 = inboxLimit) throws -> ObjectPage {
        try workspace.listObjects(
            query: ListQuery(
                objectType: nil,
                direction: nil,
                tag: CaptureIntent.inboxTag,
                status: nil,
                stance: nil,
                sort: .updated,
                descending: true,
                limit: limit,
                offset: 0
            )
        )
    }

    static func isSameFolder(_ first: String, _ second: String) -> Bool {
        guard !first.isEmpty, !second.isEmpty else {
            return false
        }
        return normalized(first) == normalized(second)
    }

    private static func normalized(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer {
                free(resolved)
            }
            return String(cString: resolved)
        }
        var standard = URL(fileURLWithPath: path).standardizedFileURL.path(percentEncoded: false)
        while standard.count > 1, standard.hasSuffix("/") {
            standard.removeLast()
        }
        return standard
    }

    private static func tagPatch(_ tags: [String]) -> ObjectPatch {
        ObjectPatch(title: nil, changedFields: [], clearedFields: [], tags: tags, body: nil)
    }
}
