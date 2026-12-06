import PluraCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var boardBeingRenamed: BoardSummary?
    @State private var boardName = ""

    var body: some View {
        VStack(spacing: 0) {
            sidebarList
            Divider()
                .padding(.horizontal, 12)
            SidebarSettingsButton()
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        .alert("Rename Board", isPresented: renameIsPresented) {
            TextField("Name", text: $boardName)
            Button("Rename") {
                renameBoard()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var sidebarList: some View {
        @Bindable var model = model
        return List(selection: $model.selection) {
            Section {
                SpaceSwitcher()
                    .selectionDisabled()
                Label("Home", systemImage: "house")
                    .tag(SidebarSelection.home)
            }
            Section {
                ForEach(ObjectType.displayOrder, id: \.self) { type in
                    Label {
                        Text(type.pluralTitle)
                    } icon: {
                        Image(systemName: type.symbolName)
                            .foregroundStyle(type.tint)
                    }
                    .badge(Int(model.count(for: type)))
                    .tag(SidebarSelection.objects(type))
                }
            }
            Section {
                ForEach(model.boards, id: \.path) { board in
                    Label(board.name, systemImage: "rectangle.3.group")
                        .tag(SidebarSelection.board(board.path))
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
            } header: {
                HStack {
                    Text("Boards")
                    Spacer()
                    Button {
                        Task {
                            await model.createBoard()
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("New Board")
                    .accessibilityLabel("New Board")
                }
            }
            if !model.tags.isEmpty {
                Section("Tags") {
                    ForEach(model.tags, id: \.tag) { tag in
                        Label(tag.tag, systemImage: "number")
                            .badge(Int(tag.count))
                            .tag(SidebarSelection.tag(tag.tag))
                    }
                }
            }
            Section {
                Label("Agent Activity", systemImage: "clock.arrow.circlepath")
                    .tag(SidebarSelection.activity)
                Label("Trash", systemImage: "trash")
                    .badge(Int(model.counts.trashed))
                    .tag(SidebarSelection.trash)
            }
        }
        .listStyle(.sidebar)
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

struct SidebarSettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    @State private var isHovered = false

    var body: some View {
        Button {
            openSettings()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "gearshape")
                    .frame(width: 18)
                Text("Settings")
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovered ? .primary : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                .quaternary.opacity(isHovered ? 1 : 0),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .help("Settings")
        .accessibilityLabel("Settings")
    }
}
