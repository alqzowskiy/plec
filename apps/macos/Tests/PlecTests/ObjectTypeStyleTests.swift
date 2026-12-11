import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct ObjectTypeStyleTests {
    @Test
    func everyTypeHasDistinctSymbolAndTitle() {
        let symbols = Set(ObjectType.displayOrder.map(\.symbolName))
        let titles = Set(ObjectType.displayOrder.map(\.pluralTitle))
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
        #expect(task != .paper)
        #expect(task.symbolName == "doc.text")
        #expect(task.pluralTitle == "task")
        #expect(task.singularTitle == "task")
        #expect(task.bodyGuidance == nil)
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
        #expect(ObjectType(storageName: "task") == nil)
        #expect("\(ObjectType.idea)" == "idea")
    }
}
