import Foundation
import PluraCore
import Testing

@testable import Plura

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
}
