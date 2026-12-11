import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct ObjectTypeStyleTests {
    @Test
    func everyTypeHasDistinctSymbolAndTitle() {
        let catalog = TypeCatalog.research
        #expect(catalog.allTypes == ObjectType.builtIns)
        let symbols = Set(catalog.allTypes.map { catalog.symbolName(of: $0) })
        let titles = Set(catalog.allTypes.map { catalog.pluralTitle(of: $0) })
        #expect(symbols.count == 4)
        #expect(titles.count == 4)
    }

    @Test
    func hostApplicationKnowsItIsUnderTest() {
        #expect(AppEnvironment.isRunningTests)
    }

    @Test
    func aTypeFromTheSpaceDescriptionFallsBackToGenericStyle() {
        let task = ObjectType(id: "task")
        let appearance = TypeCatalog.research.appearance(of: task)
        #expect(task != .paper)
        #expect(appearance.symbolName == "doc.text")
        #expect(appearance.pluralTitle == "task")
        #expect(appearance.singularTitle == "task")
        #expect(appearance.color == .gray)
        #expect(appearance.builtin == nil)
        #expect(!TypeCatalog.research.contains(task))
        #expect(ObjectType.paper.id == "paper")
        #expect(ObjectType(id: "idea") == .idea)
    }
}

@Suite
struct ObjectDragPayloadTests {
    @Test
    func payloadKeepsItsObjectTypeThroughCoding() throws {
        let payload = ObjectDragPayload(
            id: "object-id",
            path: "Ideas/Main hypothesis.md",
            title: "Main hypothesis",
            objectType: .idea,
            preview: "Targeted collection"
        )
        let decoded = try JSONDecoder().decode(
            ObjectDragPayload.self,
            from: JSONEncoder().encode(payload)
        )
        #expect(decoded == payload)
        #expect(decoded.objectType == .idea)
    }

    @Test
    func payloadKeepsATypeFromTheSpaceDescription() throws {
        let payload = ObjectDragPayload(
            id: "task-id",
            path: "Tasks/Ship it.md",
            title: "Ship it",
            objectType: ObjectType(id: "task"),
            preview: ""
        )
        let decoded = try JSONDecoder().decode(
            ObjectDragPayload.self,
            from: JSONEncoder().encode(payload)
        )
        #expect(decoded.objectType == ObjectType(id: "task"))
        #expect(decoded.typeName == "task")
        #expect(ObjectType(identifier: "task") == ObjectType(id: "task"))
        #expect(ObjectType(identifier: "Not a type") == nil)
        #expect(ObjectType(identifier: "") == nil)
        #expect("\(ObjectType.idea)" == "idea")
    }
}
