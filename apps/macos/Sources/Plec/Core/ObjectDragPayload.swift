import CoreTransferable
import PlecCore
import UniformTypeIdentifiers

nonisolated extension UTType {
    static let plecObject = UTType(exportedAs: "io.github.alqzowskiy.plura.object")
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
        ObjectType(identifier: typeName) ?? .paper
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .plecObject)
    }
}

nonisolated extension ObjectType {
    var storageName: String {
        id
    }

    init?(identifier: String) {
        guard let first = identifier.first, first.isASCII, first.isLowercase,
              identifier.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_") })
        else {
            return nil
        }
        self.init(id: identifier)
    }
}
