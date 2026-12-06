import Foundation
import PluraCore
import SwiftUI

final class ReaderNoteRouter {
    static let shared = ReaderNoteRouter()

    private struct WeakEditor {
        weak var editor: ObjectEditorModel?
    }

    private var editors: [String: WeakEditor] = [:]

    func register(_ editor: ObjectEditorModel) {
        editors = editors.filter { $0.value.editor != nil }
        editors[editor.objectID] = WeakEditor(editor: editor)
    }

    func editor(for objectID: String) -> ObjectEditorModel? {
        editors[objectID]?.editor
    }
}

enum QuoteDestination: Equatable {
    case openEditor
    case file
}

struct NoteAppender {
    let client: VaultClient
    let router: ReaderNoteRouter
    private static let attempts = 3

    func append(_ block: String, to objectID: String) async throws -> QuoteDestination {
        if let editor = router.editor(for: objectID), editor.detail != nil {
            await editor.remoteMayHaveChanged()
            if editor.hasConflict {
                try await appendToFile(block, objectID: objectID)
                editor.bodyText = QuoteFormatter.appending(block, to: editor.bodyText)
                return .openEditor
            }
            editor.bodyText = QuoteFormatter.appending(block, to: editor.bodyText)
            await editor.flush()
            return .openEditor
        }
        try await appendToFile(block, objectID: objectID)
        return .file
    }

    private func appendToFile(_ block: String, objectID: String) async throws {
        var lastFailure: (any Error)?
        for _ in 0..<Self.attempts {
            let current = try await client.perform { try $0.getObject(id: objectID) }
            let patch = ObjectPatch(
                title: nil,
                changedFields: [],
                clearedFields: [],
                tags: nil,
                body: QuoteFormatter.appending(block, to: current.body)
            )
            let revision = current.revision
            do {
                _ = try await client.perform {
                    try $0.updateObject(id: objectID, patch: patch, expectedRevision: revision)
                }
                return
            } catch let failure as PluraFailure where failure.isRevisionConflict {
                lastFailure = failure
            }
        }
        if let lastFailure {
            throw lastFailure
        }
    }
}

private struct ReaderQuoteTarget: ViewModifier {
    let editor: ObjectEditorModel

    func body(content: Content) -> some View {
        content.onAppear {
            ReaderNoteRouter.shared.register(editor)
        }
    }
}

extension View {
    func acceptsReaderQuotes(from editor: ObjectEditorModel) -> some View {
        modifier(ReaderQuoteTarget(editor: editor))
    }
}
