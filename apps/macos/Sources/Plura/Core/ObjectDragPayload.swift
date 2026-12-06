import CoreTransferable
import PluraCore
import UniformTypeIdentifiers

nonisolated extension UTType {
    static let pluraObject = UTType(exportedAs: "io.github.alqzowskiy.plura.object")
}

nonisolated struct ObjectDragPayload: Codable, Hashable, Sendable, Transferable {
    let id: String
    let path: String
    let title: String
    let typeName: String
    let preview: String

    init(id: String, path: String, title: String, objectType: ObjectType, preview: String) {
        self.id = id
        self.path = path
        self.title = title
        self.typeName = objectType.storageName
        self.preview = preview
    }

    var objectType: ObjectType {
        ObjectType(storageName: typeName) ?? .paper
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .pluraObject)
    }
}

nonisolated extension ObjectType {
    var storageName: String {
        switch self {
        case .paper: "paper"
        case .concept: "concept"
        case .idea: "idea"
        case .direction: "direction"
        }
    }

    init?(storageName: String) {
        switch storageName {
        case "paper": self = .paper
        case "concept": self = .concept
        case "idea": self = .idea
        case "direction": self = .direction
        default: return nil
        }
    }
}
