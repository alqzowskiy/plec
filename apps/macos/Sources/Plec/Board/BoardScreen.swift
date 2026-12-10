import Observation
import PlecCore
import SwiftUI

@Observable
final class BoardScreenModel {
    enum SaveNotice: Equatable {
        case combined
        case failed(String)
    }

    private struct PendingCommit {
        var base: BoardContent
        var mine: BoardContent
    }

    static let conflictRetryLimit = 3

    let path: String
    private let client: VaultClient
    private(set) var document: BoardDocument?
    private(set) var failure: String?
    private(set) var saveNotice: SaveNotice?
    private var stored: BoardDocument?
    private var editorBase: BoardContent?
    private var queuedCommit: PendingCommit?
    private var unsavedCommit: PendingCommit?
    private var isSaving = false
    private(set) var savingTask: Task<Void, Never>?

    init(path: String, client: VaultClient) {
        self.path = path
        self.client = client
    }

    var hasUnsavedChanges: Bool {
        isSaving || queuedCommit != nil || unsavedCommit != nil
    }

    func reload() async {
        if unsavedCommit != nil {
            retrySaving()
            return
        }
        guard !hasUnsavedChanges else {
            return
        }
        let path = path
        do {
            let latest = try await client.perform { try $0.readBoard(board: path) }
            guard !hasUnsavedChanges else {
                return
            }
            if latest != document {
                publish(latest)
            }
            failure = nil
        } catch {
            if document == nil {
                failure = describe(error)
            }
        }
    }

    func commit(nodes: [BoardNode], edges: [BoardEdge]) {
        let mine = BoardContent(nodes: nodes, edges: edges).withoutCards
        let base = queuedCommit?.base ?? unsavedCommit?.base ?? editorBase ?? mine
        queuedCommit = PendingCommit(base: base, mine: mine)
        unsavedCommit = nil
        editorBase = mine
        startSaving()
    }

    func retrySaving() {
        guard let unsaved = unsavedCommit else {
            return
        }
        unsavedCommit = nil
        if queuedCommit == nil {
            queuedCommit = unsaved
        } else {
            queuedCommit?.base = unsaved.base
        }
        startSaving()
    }

    func dismissNotice() {
        saveNotice = nil
    }

    private func startSaving() {
        guard !isSaving else {
            return
        }
        isSaving = true
        savingTask = Task {
            await saveQueuedCommits()
        }
    }

    private func publish(_ latest: BoardDocument) {
        stored = latest
        document = latest
        editorBase = BoardContent(document: latest).withoutCards
    }

    private func saveQueuedCommits() async {
        while let commit = queuedCommit, let current = stored ?? document {
            queuedCommit = nil
            do {
                let (saved, combined) = try await store(commit, over: current)
                stored = saved
                if case .failed = saveNotice {
                    saveNotice = nil
                }
                if combined {
                    saveNotice = .combined
                }
                if queuedCommit == nil {
                    document = saved
                    if combined {
                        editorBase = BoardContent(document: saved).withoutCards
                    }
                }
            } catch {
                let newest = queuedCommit?.mine ?? commit.mine
                queuedCommit = nil
                unsavedCommit = PendingCommit(base: commit.base, mine: newest)
                saveNotice = .failed(describe(error))
            }
        }
        isSaving = false
    }

    private func store(_ commit: PendingCommit, over current: BoardDocument) async throws -> (BoardDocument, Bool) {
        let path = path
        var theirs = current
        var conflicts = 0
        while true {
            let next = BoardMerge.merge(
                base: commit.base,
                mine: commit.mine,
                theirs: BoardContent(document: theirs).withoutCards
            )
            let revision = theirs.revision
            do {
                let saved = try await client.perform {
                    try $0.saveBoard(
                        board: path,
                        nodes: next.nodes,
                        edges: next.edges,
                        expectedRevision: revision
                    )
                }
                return (saved, next != commit.mine)
            } catch let failure as PlecFailure where failure.isRevisionConflict && conflicts < Self.conflictRetryLimit {
                conflicts += 1
                theirs = try await client.perform { try $0.readBoard(board: path) }
            }
        }
    }
}

struct BoardScreen: View {
    @Environment(AppModel.self) private var model
    @State private var screen: BoardScreenModel

    private struct ReloadKey: Hashable {
        let boards: Int
        let objects: Int
    }

    init(path: String, client: VaultClient) {
        _screen = State(initialValue: BoardScreenModel(path: path, client: client))
    }

    private var boardName: String {
        screen.document?.name ?? ""
    }

    var body: some View {
        Group {
            if let document = screen.document {
                BoardCanvas(
                    document: document,
                    onCommit: { nodes, edges in
                        screen.commit(nodes: nodes, edges: edges)
                        model.sync.noteEditing()
                    },
                    onOpenObject: { objectID in
                        Task {
                            await model.open(objectID: objectID)
                        }
                    }
                )
            } else if let failure = screen.failure {
                EmptyStateView(
                    symbol: "exclamationmark.triangle",
                    title: String(localized: "This board cannot be opened"),
                    message: failure
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .top) {
            if let notice = screen.saveNotice {
                BoardSaveBanner(notice: notice, screen: screen)
                    .padding(.top, 14)
                    .padding(.horizontal, 20)
                    .transition(.opacity)
            }
        }
        .animation(Motion.gentle, value: screen.saveNotice)
        .overlay(alignment: .topTrailing) {
            let viewers = model.sync.viewers(ofBoard: screen.path)
            if !viewers.isEmpty {
                ViewersLine(viewers: viewers)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .glassSurface(in: Capsule())
                    .padding(.top, 14)
                    .padding(.trailing, 16)
                    .allowsHitTesting(false)
            }
        }
        .background(Palette.sunken)
        .navigationTitle(boardName)
        .task(id: ReloadKey(boards: model.boardsVersion, objects: model.objectsVersion)) {
            await screen.reload()
        }
        .task(id: screen.saveNotice) {
            guard screen.saveNotice == .combined else {
                return
            }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled, screen.saveNotice == .combined {
                screen.dismissNotice()
            }
        }
    }
}

struct BoardSaveBanner: View {
    let notice: BoardScreenModel.SaveNotice
    let screen: BoardScreenModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            switch notice {
            case .combined:
                Button("OK") {
                    screen.dismissNotice()
                }
            case .failed:
                Button("Try Again") {
                    screen.retrySaving()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(maxWidth: 620)
        .panelSurface(cornerRadius: Metrics.cornerMedium)
    }

    private var symbol: String {
        switch notice {
        case .combined: "arrow.triangle.merge"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var title: String {
        switch notice {
        case .combined: String(localized: "This board was also changed elsewhere")
        case .failed: String(localized: "Your latest board changes are not saved yet")
        }
    }

    private var message: String {
        switch notice {
        case .combined:
            String(localized: "Your changes were kept and combined with the other ones.")
        case .failed(let reason):
            String(localized: "They stay on screen. Plec tries again when the board changes, or you can try now.")
                + " " + reason
        }
    }
}
