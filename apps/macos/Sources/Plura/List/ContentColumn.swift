import PluraCore
import SwiftUI

struct ContentColumn: View {
    @Environment(AppModel.self) private var model
    @State private var list = ObjectListModel()
    @FocusState private var searchIsFocused: Bool

    private struct ReloadKey: Hashable {
        let selection: SidebarSelection?
        let version: Int
    }

    var body: some View {
        Group {
            switch model.selection {
            case .trash:
                TrashListView()
            case .objects(.paper):
                listBody {
                    PapersTable(items: list.visibleItems)
                }
            default:
                listBody {
                    ObjectListView(items: list.visibleItems)
                }
            }
        }
        .navigationSplitViewColumnWidth(
            min: showsPapers ? 420 : 280,
            ideal: showsPapers ? 560 : 340,
            max: 900
        )
        .navigationTitle(title)
        .task(id: ReloadKey(selection: model.selection, version: model.objectsVersion)) {
            guard let client = model.client, let selection = model.selection else {
                return
            }
            await list.load(client: client, selection: selection)
        }
        .onChange(of: model.selection) {
            list.searchText = ""
        }
        .onChange(of: model.listSearchFocusToken) {
            searchIsFocused = true
        }
    }

    @ViewBuilder
    private func listBody(@ViewBuilder content: () -> some View) -> some View {
        @Bindable var list = list
        Group {
            if list.hasLoaded, list.items.isEmpty {
                emptyList
            } else if list.hasLoaded, list.visibleItems.isEmpty {
                EmptyStateView(
                    symbol: "magnifyingglass",
                    title: String(localized: "No matches"),
                    message: String(localized: "Nothing in this list matches the search.")
                )
            } else {
                content()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            FilterBar(text: $list.searchText, isFocused: $searchIsFocused)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task {
                        await model.createItemForCurrentSection()
                    }
                } label: {
                    Label(newItemTitle, systemImage: "plus")
                }
                .help(newItemTitle)
            }
        }
    }

    private var showsPapers: Bool {
        model.selection == .objects(.paper)
    }

    private var title: String {
        switch model.selection {
        case .objects(let type): type.pluralTitle
        case .tag(let tag): "#\(tag)"
        case .trash: String(localized: "Trash")
        case .home, .board, .activity, .none: ""
        }
    }

    private var newItemTitle: String {
        if case .objects(let type) = model.selection {
            return type.newItemTitle
        }
        return ObjectType.paper.newItemTitle
    }

    @ViewBuilder
    private var emptyList: some View {
        switch model.selection {
        case .objects(.paper):
            EmptyStateView(
                symbol: ObjectType.paper.symbolName,
                title: String(localized: "No papers yet"),
                message: String(localized: "Paste an arXiv link or a DOI to import a paper with its authors and abstract, or add one by hand."),
                actionTitle: String(localized: "Import Paper…"),
                action: { model.isArxivImportPresented = true },
                secondaryTitle: String(localized: "New Paper"),
                secondaryAction: { create(.paper) }
            )
        case .objects(.concept):
            EmptyStateView(
                symbol: ObjectType.concept.symbolName,
                title: String(localized: "No concepts yet"),
                message: String(localized: "A concept is a term you want to pin down in your own words. Link to it from anywhere with [[double brackets]]."),
                actionTitle: String(localized: "New Concept"),
                action: { create(.concept) }
            )
        case .objects(.idea):
            EmptyStateView(
                symbol: ObjectType.idea.symbolName,
                title: String(localized: "No ideas yet"),
                message: String(localized: "Write down a hypothesis while it is still rough. You can grow it, test it or drop it later."),
                actionTitle: String(localized: "New Idea"),
                action: { create(.idea) }
            )
        case .objects(.direction):
            EmptyStateView(
                symbol: ObjectType.direction.symbolName,
                title: String(localized: "No directions yet"),
                message: String(localized: "Directions are the research areas your papers and concepts are filed under."),
                actionTitle: String(localized: "New Direction"),
                action: { create(.direction) }
            )
        default:
            EmptyStateView(
                symbol: "number",
                title: String(localized: "Nothing here"),
                message: String(localized: "No object carries this tag any more.")
            )
        }
    }

    private func create(_ type: ObjectType) {
        Task {
            await model.createObject(of: type)
        }
    }
}

struct FilterBar: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "line.3.horizontal.decrease")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                TextField("", text: $text, prompt: Text("Filter").foregroundStyle(.tertiary))
                    .textFieldStyle(.plain)
                    .focused(isFocused)
                    .onExitCommand {
                        text = ""
                        isFocused.wrappedValue = false
                    }
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Clear Filter")
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            Divider()
        }
        .background(.background)
    }
}
