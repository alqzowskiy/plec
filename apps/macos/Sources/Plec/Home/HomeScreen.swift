import PlecCore
import SwiftUI

struct HomeHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text(model.currentSpaceName)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Palette.textPrimary)
                    .help(model.vaultPath)
                PresenceBar()
            }
            HStack(spacing: 6) {
                ForEach(ObjectType.displayOrder, id: \.self) { type in
                    Button {
                        model.select(type: type)
                    } label: {
                        CountChip(
                            symbol: type.symbolName,
                            tint: type.tint,
                            title: type.pluralTitle,
                            value: model.count(for: type)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct HomePanel: View {
    @Environment(AppModel.self) private var model
    @State private var recent: [ObjectSummary] = []

    private static let recentLimit: UInt32 = 12

    private struct ReloadKey: Hashable {
        let vault: String
        let objects: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                InvitationsPanel()
                InboxSection()
                VStack(alignment: .leading, spacing: 4) {
                    PanelHeader(title: String(localized: "Recently changed"))
                    if recent.isEmpty {
                        Text("Objects you add or edit appear here.")
                            .font(.callout)
                            .foregroundStyle(Palette.textTertiary)
                            .padding(.top, 2)
                    }
                    ForEach(recent, id: \.id) { summary in
                        ReferenceRow(
                            type: summary.objectType,
                            title: summary.title,
                            caption: ""
                        ) {
                            Task {
                                await model.open(objectID: summary.id)
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    PanelHeader(title: String(localized: "Boards"))
                    ForEach(model.boards, id: \.path) { board in
                        BoardLink(name: board.name) {
                            model.selection = .board(board.path)
                        }
                    }
                    Button {
                        Task {
                            await model.createBoard()
                        }
                    } label: {
                        Label("New Board", systemImage: "plus")
                            .font(.callout)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textTertiary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: ReloadKey(vault: model.vaultPath, objects: model.objectsVersion)) {
            await load()
        }
    }

    private func load() async {
        guard let client = model.client else {
            return
        }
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
        let page = try? await client.perform { try $0.listObjects(query: query) }
        guard let page, !Task.isCancelled else {
            return
        }
        recent = page.items
    }
}

struct CountChip: View {
    let symbol: String
    let tint: Color
    let title: String
    let value: UInt64
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
            Text(verbatim: String(value))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.textPrimary)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .glassSurface(in: Capsule(), isInteractive: true)
        .scaleEffect(isHovered ? 1.04 : 1)
        .animation(Motion.quick, value: isHovered)
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
    }
}

struct PanelHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.textTertiary)
            .frame(height: 22)
    }
}

struct BoardLink: View {
    let name: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "rectangle.3.group")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 20, height: 20)
                Text(name)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                isHovered ? Palette.hover : .clear,
                in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .onHover { isHovered = $0 }
    }
}
