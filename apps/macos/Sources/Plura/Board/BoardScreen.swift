import Observation
import PluraCore
import SwiftUI

@Observable
final class BoardScreenModel {
    let path: String
    private let client: VaultClient
    private(set) var document: BoardDocument?
    private(set) var failure: String?
    private var queuedCommit: (nodes: [BoardNode], edges: [BoardEdge])?
    private var isSaving = false

    init(path: String, client: VaultClient) {
        self.path = path
        self.client = client
    }

    func reload() async {
        guard !isSaving, queuedCommit == nil else {
            return
        }
        let path = path
        do {
            let latest = try await client.perform { try $0.readBoard(board: path) }
            if latest != document {
                document = latest
            }
            failure = nil
        } catch {
            if document == nil {
                failure = describe(error)
            }
        }
    }

    func commit(nodes: [BoardNode], edges: [BoardEdge]) {
        queuedCommit = (nodes, edges)
        guard !isSaving else {
            return
        }
        Task {
            await saveQueuedCommits()
        }
    }

    private func saveQueuedCommits() async {
        isSaving = true
        let path = path
        while let commit = queuedCommit, let revision = document?.revision {
            queuedCommit = nil
            do {
                document = try await client.perform {
                    try $0.saveBoard(
                        board: path,
                        nodes: commit.nodes,
                        edges: commit.edges,
                        expectedRevision: revision
                    )
                }
            } catch {
                queuedCommit = nil
                document = try? await client.perform { try $0.readBoard(board: path) }
            }
        }
        isSaving = false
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
        .background(Palette.sunken)
        .navigationTitle(boardName)
        .task(id: ReloadKey(boards: model.boardsVersion, objects: model.objectsVersion)) {
            await screen.reload()
        }
    }
}
