import PlecCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @AppStorage("sidebar.tagsExpanded") private var tagsAreExpanded = true
    @State private var boardBeingRenamed: BoardSummary?
    @State private var boardName = ""

    var body: some View {
        VStack(spacing: 0) {
            SpaceSwitcher()
                .padding(.horizontal, 10)
                .padding(.top, AtlasMetrics.titleBarInset)
                .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    SidebarSearchButton()
                        .padding(.bottom, 6)
                    SidebarRow(
                        title: String(localized: "Home"),
                        symbol: "house",
                        isSelected: model.selection == .home || model.selection == nil
                    ) {
                        model.selection = .home
                        model.selectedObjectID = nil
                    }
                    SidebarSectionHeader(title: String(localized: "Library"))
                    ForEach(model.typeCatalog.visibleAppearances, id: \.type) { appearance in
                        SidebarRow(
                            title: appearance.pluralTitle,
                            symbol: appearance.symbolName,
                            tint: appearance.tint,
                            count: model.count(for: appearance.type),
                            isSelected: model.selection == .objects(appearance.type)
                        ) {
                            model.select(type: appearance.type)
                        }
                    }
                    SidebarSectionHeader(title: String(localized: "Boards")) {
                        Button {
                            Task {
                                await model.createBoard()
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.textTertiary)
                        .help("New Board")
                        .accessibilityLabel("New Board")
                    }
                    ForEach(model.boards, id: \.path) { board in
                        SidebarRow(
                            title: board.name,
                            symbol: "rectangle.3.group",
                            viewers: model.sync.viewers(ofBoard: board.path),
                            isSelected: model.selection == .board(board.path)
                        ) {
                            model.selection = .board(board.path)
                        }
                        .contextMenu {
                            Button("Rename…") {
                                boardName = board.name
                                boardBeingRenamed = board
                            }
                            Button("Move to Trash", role: .destructive) {
                                Task {
                                    model.selection = .board(board.path)
                                    await model.trashSelection()
                                }
                            }
                        }
                    }
                    if !model.tags.isEmpty {
                        SidebarSectionHeader(title: String(localized: "Tags")) {
                            Button {
                                withAnimation(Motion.quick) {
                                    tagsAreExpanded.toggle()
                                }
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .rotationEffect(.degrees(tagsAreExpanded ? 90 : 0))
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Palette.textTertiary)
                            .accessibilityLabel(tagsAreExpanded ? Text("Hide Tags") : Text("Show Tags"))
                        }
                        if tagsAreExpanded {
                            ForEach(model.tags, id: \.tag) { tag in
                                SidebarRow(
                                    title: tag.tag,
                                    symbol: "number",
                                    count: tag.count,
                                    isSelected: model.selection == .tag(tag.tag)
                                ) {
                                    model.selection = .tag(tag.tag)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            Hairline()
            VStack(alignment: .leading, spacing: 1) {
                SidebarRow(
                    title: String(localized: "Agent Activity"),
                    symbol: "clock.arrow.circlepath",
                    unseen: model.agentActivity.unseenCount,
                    isSelected: model.selection == .activity
                ) {
                    model.selection = .activity
                }
                SidebarRow(
                    title: String(localized: "Trash"),
                    symbol: "trash",
                    count: model.counts.trashed,
                    isSelected: model.selection == .trash
                ) {
                    model.selection = .trash
                }
                SidebarRow(
                    title: String(localized: "Settings"),
                    symbol: "gearshape",
                    isSelected: false
                ) {
                    openSettings()
                }
            }
            .padding(8)
        }
        .overlay(alignment: .topTrailing) {
            HistoryButtons()
                .padding(.top, 6)
                .padding(.trailing, 8)
        }
        .alert("Rename Board", isPresented: renameIsPresented) {
            TextField("Name", text: $boardName)
            Button("Rename") {
                renameBoard()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var renameIsPresented: Binding<Bool> {
        Binding(
            get: { boardBeingRenamed != nil },
            set: { isPresented in
                if !isPresented {
                    boardBeingRenamed = nil
                }
            }
        )
    }

    private func renameBoard() {
        guard let board = boardBeingRenamed, let client = model.client else {
            return
        }
        let name = boardName
        Task {
            do {
                let renamed = try await client.perform {
                    try $0.renameBoard(board: board.path, name: name)
                }
                await model.refreshSidebar()
                if model.selection == .board(board.path) {
                    model.selection = .board(renamed.path)
                }
            } catch {
                model.alertMessage = describe(error)
            }
        }
    }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    var tint: Color = Palette.textSecondary
    var count: UInt64?
    var viewers: [ObjectViewer] = []
    var unseen = 0
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    private var fill: Color {
        if isSelected {
            return Palette.selection
        }
        return isHovered ? Palette.hover : .clear
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Palette.textPrimary : Palette.textPrimary.opacity(0.82))
                    .lineLimit(1)
                Spacer(minLength: 4)
                ViewerAvatars(viewers: viewers, size: 14)
                if unseen > 0 {
                    UnseenBadge(count: unseen)
                }
                if let count, count > 0 {
                    Text(verbatim: String(count))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: Metrics.sidebarRowHeight)
            .background(fill, in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct SidebarSectionHeader<Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.textTertiary)
            Spacer(minLength: 0)
            accessory
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .frame(height: 24)
        .padding(.top, 12)
    }
}

extension SidebarSectionHeader where Accessory == EmptyView {
    init(title: String) {
        self.title = title
        accessory = EmptyView()
    }
}

struct SidebarSearchButton: View {
    @Environment(AppModel.self) private var model
    @State private var isHovered = false

    var body: some View {
        Button {
            withAnimation(Motion.quick) {
                model.isQuickOpenPresented = true
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 18)
                Text("Search")
                    .font(.system(size: 13))
                Spacer(minLength: 4)
                Text(verbatim: "\u{2318}K")
                    .font(.system(size: 11))
            }
            .foregroundStyle(Palette.textTertiary)
            .padding(.horizontal, 8)
            .frame(height: Metrics.sidebarRowHeight)
            .background(
                isHovered ? Palette.selection : Palette.hover,
                in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
                    .strokeBorder(Palette.line, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("Search")
    }
}
