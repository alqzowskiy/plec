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
                ForEach(model.typeCatalog.visibleAppearances, id: \.type) { appearance in
                    Button {
                        model.select(type: appearance.type)
                    } label: {
                        CountChip(
                            symbol: appearance.symbolName,
                            tint: appearance.tint,
                            title: appearance.pluralTitle,
                            value: model.count(for: appearance.type)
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
    @State private var opened: [QuickOpenResult] = []
    @State private var changed: [ObjectSummary] = []

    private static let openedLimit = 8
    private static let changedLimit: UInt32 = 12

    private struct ReloadKey: Hashable {
        let vault: String
        let objects: Int
        let boards: Int
        let recent: [RecentItem]
    }

    private var changedSinceOpened: [ObjectSummary] {
        let openedIDs = Set(opened.map(\.id))
        return changed.filter {
            !openedIDs.contains(QuickOpenResult.object(id: $0.id, type: $0.objectType, title: "", detail: "").id)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                InvitationsPanel()
                SpaceProblemBanner()
                ProjectRootBanner()
                if !opened.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        PanelHeader(title: String(localized: "Recently opened"))
                        ForEach(opened) { result in
                            row(for: result)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    PanelHeader(title: String(localized: "Create"))
                    HomeCreateButtons()
                }
                InboxSection()
                if opened.isEmpty || !changedSinceOpened.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        PanelHeader(title: String(localized: "Recently changed"))
                        if changedSinceOpened.isEmpty {
                            Text("Objects you add or edit appear here.")
                                .font(.callout)
                                .foregroundStyle(Palette.textTertiary)
                                .padding(.top, 2)
                        }
                        ForEach(changedSinceOpened, id: \.id) { summary in
                            ReferenceRow(
                                type: summary.objectType,
                                title: summary.title,
                                caption: ""
                            ) {
                                open(summary.id)
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(
            id: ReloadKey(
                vault: model.vaultPath,
                objects: model.objectsVersion,
                boards: model.boardsVersion,
                recent: model.recentItems
            )
        ) {
            await load()
        }
    }

    @ViewBuilder
    private func row(for result: QuickOpenResult) -> some View {
        switch result {
        case .object(let id, let type, let title, _):
            ReferenceRow(type: type, title: title, caption: "") {
                open(id)
            }
        case .board(let path, let name):
            BoardLink(name: name) {
                model.selection = .board(path)
            }
        case .create:
            EmptyView()
        }
    }

    private func open(_ objectID: String) {
        Task {
            await model.open(objectID: objectID)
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
            limit: Self.changedLimit,
            offset: 0
        )
        let page = try? await client.perform { try $0.listObjects(query: query) }
        let recent = await model.recentResults(limit: Self.openedLimit)
        guard let page, !Task.isCancelled else {
            return
        }
        opened = recent
        changed = page.items
    }
}

struct HomeCreateButtons: View {
    @Environment(AppModel.self) private var model

    private let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    var body: some View {
        let catalog = model.typeCatalog
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(catalog.newItemKinds, id: \.self) { kind in
                HomeCreateButton(
                    symbol: kind.symbolName(in: catalog),
                    tint: kind.tint(in: catalog),
                    title: kind.title(in: catalog),
                    label: kind.newItemTitle(in: catalog)
                ) {
                    Task {
                        await model.create(kind)
                    }
                }
            }
            if catalog.hasPapers {
                HomeCreateButton(
                    symbol: "square.and.arrow.down",
                    tint: Palette.textSecondary,
                    title: String(localized: "Import…"),
                    label: String(localized: "Import Paper…")
                ) {
                    model.isArxivImportPresented = true
                }
            }
        }
    }
}

struct HomeCreateButton: View {
    let symbol: String
    let tint: Color
    let title: String
    let label: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                isHovered ? Palette.selection : Palette.hover,
                in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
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
