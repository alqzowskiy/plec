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
