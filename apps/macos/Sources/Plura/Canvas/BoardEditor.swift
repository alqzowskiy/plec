import Foundation
import PluraCore

enum BoardReconciliation: Equatable {
    case unchanged
    case cardsRefreshed
    case staleEcho
    case external(inserted: Set<String>, removed: Set<String>)
}

enum BoardEditorChange: Equatable {
    case performed
    case restored
}

final class BoardEditor {
    static let pendingCommitLimit = 32

    private(set) var content: BoardContent
    var selection: CanvasSelection = .empty
    var commitHandler: ([BoardNode], [BoardEdge]) -> Void
    var changeHandler: (BoardEditorChange) -> Void = { _ in }
    private let undoManagerProvider: () -> UndoManager?
    private var pendingCommits: [BoardContent] = []

    init(
        content: BoardContent = BoardContent(),
        undoManagerProvider: @escaping () -> UndoManager?,
        commitHandler: @escaping ([BoardNode], [BoardEdge]) -> Void = { _, _ in }
    ) {
        self.content = content
        self.undoManagerProvider = undoManagerProvider
        self.commitHandler = commitHandler
    }

    var hasPendingCommits: Bool {
        !pendingCommits.isEmpty
    }

    @discardableResult
    func perform(
        _ actionName: String,
        selecting newSelection: CanvasSelection? = nil,
        _ change: (inout BoardContent) -> Void
    ) -> Bool {
        var next = content
        change(&next)
        guard next != content else {
            if let newSelection {
                selection = newSelection.restricted(to: content)
            }
            return false
        }
        let before = content
        let selectionBefore = selection
        content = next
        selection = (newSelection ?? selection).restricted(to: next)
        if let undoManager = undoManagerProvider() {
            undoManager.beginUndoGrouping()
            registerUndo(
                on: undoManager,
                restoring: before,
                selection: selectionBefore,
                counterpart: next,
                counterpartSelection: selection,
                actionName: actionName
            )
            undoManager.endUndoGrouping()
        }
        commit()
        changeHandler(.performed)
        return true
    }

    func receive(_ incoming: BoardContent) -> BoardReconciliation {
        let incomingStructure = incoming.withoutCards
        if incomingStructure == content.withoutCards {
            pendingCommits.removeAll()
            guard incoming != content else { return .unchanged }
            content = incoming
            return .cardsRefreshed
        }
        if let index = pendingCommits.firstIndex(of: incomingStructure) {
            pendingCommits.removeFirst(index + 1)
            return .staleEcho
        }
        let previousIds = content.nodeIds
        let incomingIds = incoming.nodeIds
        content = incoming
        pendingCommits.removeAll()
        selection = selection.restricted(to: incoming)
        undoManagerProvider()?.removeAllActions(withTarget: self)
        return .external(inserted: incomingIds.subtracting(previousIds), removed: previousIds.subtracting(incomingIds))
    }

    func reset(to newContent: BoardContent) {
        content = newContent
        pendingCommits.removeAll()
        selection = .empty
        undoManagerProvider()?.removeAllActions(withTarget: self)
    }

    func discardUndoHistory() {
        undoManagerProvider()?.removeAllActions(withTarget: self)
    }

    private func commit() {
        pendingCommits.append(content.withoutCards)
        if pendingCommits.count > Self.pendingCommitLimit {
            pendingCommits.removeFirst(pendingCommits.count - Self.pendingCommitLimit)
        }
        commitHandler(content.nodes, content.edges)
    }

    private func registerUndo(
        on undoManager: UndoManager,
        restoring target: BoardContent,
        selection targetSelection: CanvasSelection,
        counterpart: BoardContent,
        counterpartSelection: CanvasSelection,
        actionName: String
    ) {
        undoManager.registerUndo(withTarget: self) { [weak undoManager] editor in
            guard let undoManager else { return }
            editor.restore(
                target,
                selection: targetSelection,
                counterpart: counterpart,
                counterpartSelection: counterpartSelection,
                actionName: actionName,
                undoManager: undoManager
            )
        }
        undoManager.setActionName(actionName)
    }

    private func restore(
        _ target: BoardContent,
        selection targetSelection: CanvasSelection,
        counterpart: BoardContent,
        counterpartSelection: CanvasSelection,
        actionName: String,
        undoManager: UndoManager
    ) {
        let fresher = content
        content = target.mergingCards(from: fresher)
        selection = targetSelection.restricted(to: content)
        registerUndo(
            on: undoManager,
            restoring: counterpart,
            selection: counterpartSelection,
            counterpart: target,
            counterpartSelection: targetSelection,
            actionName: actionName
        )
        commit()
        changeHandler(.restored)
    }
}
