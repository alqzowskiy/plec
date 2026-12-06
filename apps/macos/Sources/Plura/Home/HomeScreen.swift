import PluraCore
import SwiftUI

struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @State private var graph: GraphData?
    @State private var recent: [ObjectSummary] = []

    private static let graphNodeLimit: UInt32 = 400
    private static let recentLimit: UInt32 = 8

    private struct ReloadKey: Hashable {
        let vault: String
        let objects: Int
        let boards: Int
    }

    private var hasObjects: Bool {
        ObjectType.displayOrder.contains { model.count(for: $0) > 0 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                InboxSection()
                statistics
                graphCard
                HStack(alignment: .top, spacing: 28) {
                    recentColumn
                    boardsColumn
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 30)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(.background)
        .navigationTitle(model.currentSpaceName)
        .task(
            id: ReloadKey(
                vault: model.vaultPath,
                objects: model.objectsVersion,
                boards: model.boardsVersion
            )
        ) {
            await load()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.currentSpaceName)
                .font(.system(size: 30, weight: .bold))
            Text(model.vaultPath)
                .font(.callout)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private var statistics: some View {
        HStack(spacing: 12) {
            ForEach(ObjectType.displayOrder, id: \.self) { type in
                Button {
                    model.select(type: type)
                } label: {
                    StatisticTile(
                        symbol: type.symbolName,
                        tint: type.tint,
                        title: type.pluralTitle,
                        value: model.count(for: type)
                    )
                }
                .buttonStyle(.plain)
            }
            StatisticTile(
                symbol: "rectangle.3.group",
                tint: .secondary,
                title: String(localized: "Boards"),
                value: model.counts.boards
            )
        }
    }

    private var graphCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle(String(localized: "Graph"))
                Spacer()
                if let graph, graph.totalNodes > UInt64(graph.nodes.count) {
                    Text("Showing the \(graph.nodes.count) most connected of \(Int(graph.totalNodes))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Group {
                if let graph, !graph.nodes.isEmpty {
                    GraphView(data: graph) { objectID in
                        Task {
                            await model.open(objectID: objectID)
                        }
                    }
                } else if graph != nil {
                    EmptyStateView(
                        symbol: "point.3.connected.trianglepath.dotted",
                        title: String(localized: "Nothing to connect yet"),
                        message: String(localized: "Add a few objects and link them with [[double brackets]]. Their connections will show up here."),
                        actionTitle: String(localized: "Import from arXiv…"),
                        action: { model.isArxivImportPresented = true },
                        secondaryTitle: ObjectType.concept.newItemTitle,
                        secondaryAction: {
                            Task {
                                await model.createObject(of: .concept)
                            }
                        }
                    )
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 430)
            .frame(maxWidth: .infinity)
            .background(
                Color.primary.opacity(0.03),
                in: RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous))
        }
    }

    private var recentColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(String(localized: "Recently changed"))
            if recent.isEmpty {
                Text("Objects you add or edit appear here.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
            ForEach(recent, id: \.id) { summary in
                ReferenceRow(
                    type: summary.objectType,
                    title: summary.title,
                    caption: summary.objectType.singularTitle
                ) {
                    Task {
                        await model.open(objectID: summary.id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var boardsColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(String(localized: "Boards"))
            ForEach(model.boards, id: \.path) { board in
                Button {
                    model.selection = .board(board.path)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "rectangle.3.group")
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                        Text(board.name)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button {
                Task {
                    await model.createBoard()
                }
            } label: {
                Label("New Board", systemImage: "plus")
                    .font(.callout)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
        }
        .frame(width: 260, alignment: .leading)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .tracking(0.4)
    }

    private func load() async {
        guard let client = model.client else {
            return
        }
        let nodeLimit = Self.graphNodeLimit
        let query = ListQuery(
            objectType: nil,
            direction: nil,
            tag: nil,
            status: nil,
            stance: nil,
            sort: .updated,
            descending: true,
            limit: Self.recentLimit,
            offset: 0
        )
        let loaded = try? await client.perform { workspace in
            (try workspace.graph(nodeLimit: nodeLimit), try workspace.listObjects(query: query).items)
        }
        guard let loaded, !Task.isCancelled else {
            return
        }
        if loaded.0 != graph {
            graph = loaded.0
        }
        recent = loaded.1
    }
}

struct StatisticTile: View {
    let symbol: String
    let tint: Color
    let title: String
    let value: UInt64

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(verbatim: String(value))
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous))
    }
}
