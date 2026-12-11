import PlecCore
import SwiftUI

struct ContentColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(ObjectListModel.self) private var list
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
            case .objects(let type) where model.listViewMode(for: type) != .list:
                listBody {
                    WideListContent(type: type, mode: model.listViewMode(for: type), list: list)
                }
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
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if case .objects(let type) = model.selection {
                        ListViewSwitcher(type: type)
                    }
                    Button {
                        Task {
                            await model.createItemForCurrentSection()
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textSecondary)
                    .background(Palette.hover, in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous))
                    .help(newItemTitle)
                    .accessibilityLabel(newItemTitle)
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 6)
                FilterBar(
                    text: $list.searchText,
                    isFocused: $searchIsFocused,
                    prompt: FilterBar.prompt(for: model.selection),
                    showsPaperSort: showsPapers
                )
            }
        }
    }

    private var showsPapers: Bool {
        model.selection == .objects(.paper) && model.wideListMode == nil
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
        return String(localized: "New…")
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
    var prompt = String(localized: "Filter")
    var showsPaperSort = false

    static func prompt(for selection: SidebarSelection?) -> String {
        switch selection {
        case .objects(.paper): String(localized: "Filter Papers")
        case .objects(.concept): String(localized: "Filter Concepts")
        case .objects(.idea): String(localized: "Filter Ideas")
        case .objects(.direction): String(localized: "Filter Directions")
        case .tag(let tag): String(localized: "Filter #\(tag)")
        case .objects, .home, .board, .activity, .trash, .none: String(localized: "Filter")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "line.3.horizontal.decrease")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                TextField("", text: $text, prompt: Text(prompt).foregroundStyle(.tertiary))
                    .textFieldStyle(.plain)
                    .accessibilityLabel(prompt)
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
                if showsPaperSort {
                    PaperSortMenu()
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            Hairline()
        }
    }
}
