import Foundation
import Observation
import PluraCore

@Observable
final class ObjectListModel {
    private(set) var items: [ObjectSummary] = []
    private(set) var hasLoaded = false
    var searchText = ""

    func load(client: VaultClient, selection: SidebarSelection) async {
        let query: ListQuery
        switch selection {
        case .objects(let type):
            query = Self.query(type: type, tag: nil)
        case .tag(let tag):
            query = Self.query(type: nil, tag: tag)
        case .home, .board, .activity, .trash:
            items = []
            hasLoaded = true
            return
        }
        let page = try? await client.perform { try $0.listObjects(query: query) }
        items = page?.items ?? []
        hasLoaded = true
    }

    private static func query(type: ObjectType?, tag: String?) -> ListQuery {
        ListQuery(
            objectType: type,
            direction: nil,
            tag: tag,
            status: nil,
            stance: nil,
            sort: .title,
            descending: false,
            limit: 0,
            offset: 0
        )
    }

    var visibleItems: [ObjectSummary] {
        let needle = searchText.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else {
            return items
        }
        return items.filter { $0.matches(needle) }
    }
}

extension ObjectSummary {
    func matches(_ needle: String) -> Bool {
        var haystacks: [String] = [title, preview]
        haystacks.append(contentsOf: tags)
        haystacks.append(contentsOf: fields.list("authors"))
        haystacks.append(contentsOf: fields.list("directions"))
        haystacks.append(fields.text("venue") ?? "")
        haystacks.append(fields.integer("year").map { String($0) } ?? "")
        return haystacks.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}
