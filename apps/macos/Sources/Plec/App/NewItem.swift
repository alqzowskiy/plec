import PlecCore
import SwiftUI

enum NewItemKind: Hashable {
    case object(ObjectType)
    case board

    static let all: [NewItemKind] = ObjectType.displayOrder.map { .object($0) } + [.board]

    var storageName: String {
        switch self {
        case .object(let type): type.storageName
        case .board: "board"
        }
    }

    var title: String {
        switch self {
        case .object(let type): type.singularTitle
        case .board: String(localized: "Board")
        }
    }

    var newItemTitle: String {
        switch self {
        case .object(let type): type.newItemTitle
        case .board: String(localized: "New Board")
        }
    }

    var symbolName: String {
        switch self {
        case .object(let type): type.symbolName
        case .board: "rectangle.3.group"
        }
    }

    var tint: Color {
        switch self {
        case .object(let type): type.tint
        case .board: Palette.textSecondary
        }
    }

    func createTitle(named name: String) -> String {
        switch self {
        case .object(.paper): String(localized: "Create Paper named “\(name)”")
        case .object(.concept): String(localized: "Create Concept named “\(name)”")
        case .object(.idea): String(localized: "Create Idea named “\(name)”")
        case .object(.direction): String(localized: "Create Direction named “\(name)”")
        case .object: String(localized: "Create “\(name)”?")
        case .board: String(localized: "Create Board named “\(name)”")
        }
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
    @State private var choice: NewItemKind? = .object(.paper)
    @FocusState private var listIsFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What do you want to create?")
                .font(.headline)
            List(NewItemKind.all, id: \.self, selection: $choice) { kind in
                Label {
                    Text(kind.title)
                } icon: {
                    Image(systemName: kind.symbolName)
                        .foregroundStyle(kind.tint)
                }
                .padding(.vertical, 3)
            }
            .listStyle(.bordered)
            .frame(height: 168)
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
