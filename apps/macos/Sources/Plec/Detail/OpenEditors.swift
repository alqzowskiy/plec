import AppKit

@MainActor
final class OpenEditors {
    static let shared = OpenEditors()

    private struct Entry {
        weak var editor: ObjectEditorModel?
    }

    private var entries: [Entry] = []
    private(set) var terminationTask: Task<Void, Never>?
    var failureHandler: (String) -> Void = { _ in }

    var editors: [ObjectEditorModel] {
        entries.compactMap(\.editor)
    }

    var hasUnsavedWork: Bool {
        editors.contains { $0.needsSaving }
    }

    func register(_ editor: ObjectEditorModel) {
        entries.removeAll { $0.editor == nil || $0.editor === editor }
        entries.append(Entry(editor: editor))
    }

    func saveAll() async -> [ObjectEditorModel.LeavingOutcome] {
        var outcomes: [ObjectEditorModel.LeavingOutcome] = []
        for editor in editors {
            outcomes.append(await editor.saveBeforeLeaving())
        }
        entries.removeAll { $0.editor == nil }
        return outcomes
    }

    func terminationReply(answer: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        guard hasUnsavedWork else {
            return .terminateNow
        }
        terminationTask = Task {
            let failures = await saveAll().compactMap(\.failureMessage)
            if let failure = failures.first {
                failureHandler(failure)
                answer(false)
            } else {
                answer(true)
            }
        }
        return .terminateLater
    }
}
