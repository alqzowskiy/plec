import PlecCore
import SwiftUI

enum QuickOpenResult: Identifiable, Hashable {
    case object(id: String, type: ObjectType, title: String, detail: String)
    case board(path: String, name: String)
    case create(NewItemKind, title: String)

    var id: String {
        switch self {
        case .object(let id, _, _, _): "object:\(id)"
        case .board(let path, _): "board:\(path)"
        case .create(let kind, let title): "create:\(kind.storageName):\(title)"
        }
    }

    var title: String {
        switch self {
        case .object(_, _, let title, _): title
        case .board(_, let name): name
        case .create(_, let title): title
        }
    }
}

enum QuickOpenSearch {
    static func results(
        query: String = "",
        recent: [QuickOpenResult],
        found: [QuickOpenResult],
        creatable: [NewItemKind] = TypeCatalog.research.newItemKinds
    ) -> [QuickOpenResult] {
        var seen: Set<String> = []
        let listed = (recent + found).filter { seen.insert($0.id).inserted }
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchesExactly = listed.contains {
            $0.title.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        guard !name.isEmpty, !matchesExactly else {
            return listed
        }
        return listed + creatable.map { .create($0, title: name) }
    }
}

struct QuickOpenOverlay: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [QuickOpenResult] = []
    @State private var highlighted = 0
    @FocusState private var queryIsFocused: Bool

    private static let objectLimit: UInt32 = 8
    private static let recentLimit = 8

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture(perform: dismiss)
            panel
                .padding(.top, 96)
        }
        .transition(.opacity)
        .task(id: query) {
            await search()
        }
        .onAppear {
            queryIsFocused = true
        }
        .onExitCommand(perform: dismiss)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("", text: $query, prompt: Text(searchPrompt))
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($queryIsFocused)
                    .onSubmit(openHighlighted)
                    .onKeyPress(.downArrow) {
                        moveHighlight(by: 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        moveHighlight(by: -1)
                        return .handled
                    }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            if !results.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                                QuickOpenRow(result: result, isHighlighted: index == highlighted)
                                    .id(result.id)
                                    .onTapGesture {
                                        open(result)
                                    }
                                    .onHover { hovering in
                                        if hovering {
                                            highlighted = index
                                        }
                                    }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 360)
                    .onChange(of: highlighted) { _, index in
                        if results.indices.contains(index) {
                            proxy.scrollTo(results[index].id)
                        }
                    }
                }
            }
        }
        .frame(width: 580)
        .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 30, y: 14)
    }

    private var searchPrompt: String {
        model.typeCatalog.isResearchLike
            ? String(localized: "Search papers, concepts, ideas and boards")
            : String(localized: "Search notes and boards")
    }

    private func moveHighlight(by offset: Int) {
        guard !results.isEmpty else {
            return
        }
        highlighted = (highlighted + offset + results.count) % results.count
    }

    private func openHighlighted() {
        if results.indices.contains(highlighted) {
            open(results[highlighted])
        }
    }

    private func open(_ result: QuickOpenResult) {
        dismiss()
        switch result {
        case .object(let id, _, _, _):
            Task {
                await model.open(objectID: id)
            }
        case .board(let path, _):
            model.selection = .board(path)
        case .create(let kind, let title):
            Task {
                await model.create(kind, named: title)
            }
        }
    }

    private func dismiss() {
        withAnimation(Motion.quick) {
            model.isQuickOpenPresented = false
        }
    }

    private func search() async {
        guard let client = model.client else {
            return
        }
        let text = query.trimmingCharacters(in: .whitespaces)
        let limit = Self.objectLimit
        let found = try? await client.perform { workspace in
            let suggested = try workspace.suggest(text: text, limit: limit)
            let hits = text.isEmpty ? [] : try workspace.search(text: text, objectTypes: [], limit: limit)
            return (suggested, hits)
        }
        guard !Task.isCancelled, let found else {
            return
        }
        var seen: Set<String> = []
        var objects: [QuickOpenResult] = []
        for suggestion in found.0 where seen.insert(suggestion.id).inserted {
            objects.append(
                .object(id: suggestion.id, type: suggestion.objectType, title: suggestion.title, detail: "")
            )
        }
        for hit in found.1 where seen.insert(hit.id).inserted {
            objects.append(
                .object(id: hit.id, type: hit.objectType, title: hit.title, detail: hit.snippet)
            )
        }
        let boards = model.boards
            .filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) }
            .map { QuickOpenResult.board(path: $0.path, name: $0.name) }
        let recent = text.isEmpty ? await model.recentResults(limit: Self.recentLimit) : []
        guard !Task.isCancelled else {
            return
        }
        results = QuickOpenSearch.results(
            query: text,
            recent: recent,
            found: objects + boards,
            creatable: model.typeCatalog.newItemKinds
        )
        highlighted = 0
    }
}

struct QuickOpenRow: View {
    let result: QuickOpenResult
    let isHighlighted: Bool
    @Environment(\.typeCatalog) private var catalog

    var body: some View {
        HStack(spacing: 10) {
            switch result {
            case .object(_, let type, let title, let detail):
                TypeGlyph(type: type)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Text(catalog.singularTitle(of: type))
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            case .board(_, let name):
                Image(systemName: "rectangle.3.group")
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                Text(name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("Board")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            case .create(let kind, let title):
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(kind.tint(in: catalog))
                    .frame(width: 22, height: 22)
                Text(kind.createTitle(named: title, in: catalog))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isHighlighted ? Color.accentColor.opacity(0.16) : Color.clear,
            in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}
