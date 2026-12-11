import PlecCore
import SwiftUI

enum NewItemKind: Hashable {
    case object(ObjectType)
    case board

    var storageName: String {
        switch self {
        case .object(let type): type.storageName
        case .board: "board"
        }
    }

    func title(in catalog: TypeCatalog) -> String {
        switch self {
        case .object(let type): catalog.singularTitle(of: type)
        case .board: String(localized: "Board")
        }
    }

    func newItemTitle(in catalog: TypeCatalog) -> String {
        switch self {
        case .object(let type): catalog.newItemTitle(of: type)
        case .board: String(localized: "New Board")
        }
    }

    func symbolName(in catalog: TypeCatalog) -> String {
        switch self {
        case .object(let type): catalog.symbolName(of: type)
        case .board: "rectangle.3.group"
        }
    }

    func tint(in catalog: TypeCatalog) -> Color {
        switch self {
        case .object(let type): catalog.tint(of: type)
        case .board: Palette.textSecondary
        }
    }

    func createTitle(named name: String, in catalog: TypeCatalog) -> String {
        switch self {
        case .object(let type): catalog.appearance(of: type).createTitle(named: name)
        case .board: String(localized: "Create Board named “\(name)”")
        }
    }
}

extension TypeCatalog {
    var newItemKinds: [NewItemKind] {
        visibleTypes.map { .object($0) } + [.board]
    }
}

extension AppModel {
    func create(_ kind: NewItemKind, named name: String? = nil) async {
        switch kind {
        case .object(let type):
            await createObject(of: type, title: name)
        case .board:
            if let name {
                await createBoard(named: name)
            } else {
                await createBoard()
            }
        }
    }
}

struct NewItemSheet: View {
    @Environment(AppModel.self) private var model
    @State private var choice: NewItemKind?
    @FocusState private var listIsFocused: Bool

    private var kinds: [NewItemKind] {
        model.typeCatalog.newItemKinds
    }

    var body: some View {
        let catalog = model.typeCatalog
        VStack(alignment: .leading, spacing: 14) {
            Text("What do you want to create?")
                .font(.headline)
            List(kinds, id: \.self, selection: $choice) { kind in
                Label {
                    Text(kind.title(in: catalog))
                } icon: {
                    Image(systemName: kind.symbolName(in: catalog))
                        .foregroundStyle(kind.tint(in: catalog))
                }
                .padding(.vertical, 3)
            }
            .listStyle(.bordered)
            .frame(height: min(CGFloat(kinds.count) * 28 + 28, 308))
            .focused($listIsFocused)
            .contextMenu(forSelectionType: NewItemKind.self) { _ in
            } primaryAction: { kinds in
                if let kind = kinds.first {
                    create(kind)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    model.isNewItemChooserPresented = false
                }
                .keyboardShortcut(.cancelAction)
                Button("Create") {
                    if let choice {
                        create(choice)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(choice == nil)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            choice = kinds.first
            listIsFocused = true
        }
    }

    private func create(_ kind: NewItemKind) {
        model.isNewItemChooserPresented = false
        Task {
            await model.create(kind)
        }
    }
}
