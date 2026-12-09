import PlecCore

nonisolated enum BoardMerge {
    static func merge(base: BoardContent, mine: BoardContent, theirs: BoardContent) -> BoardContent {
        let nodes = merged(
            base: base.nodes,
            mine: mine.nodes,
            theirs: theirs.nodes,
            id: \.id,
            same: { $0.withoutCard == $1.withoutCard }
        )
        let nodeIds = Set(nodes.map(\.id))
        let edges = merged(
            base: base.edges,
            mine: mine.edges,
            theirs: theirs.edges,
            id: \.id,
            same: { $0 == $1 }
        )
        return BoardContent(
            nodes: nodes,
            edges: edges.filter { nodeIds.contains($0.fromNode) && nodeIds.contains($0.toNode) }
        )
    }

    private static func merged<Element>(
        base: [Element],
        mine: [Element],
        theirs: [Element],
        id: (Element) -> String,
        same: (Element, Element) -> Bool
    ) -> [Element] {
        let baseById = Dictionary(base.map { (id($0), $0) }) { first, _ in first }
        let mineIds = Set(mine.map(id))
        let theirsById = Dictionary(theirs.map { (id($0), $0) }) { first, _ in first }
        var result: [Element] = []
        for element in mine {
            let key = id(element)
            guard let original = baseById[key] else {
                result.append(element)
                continue
            }
            if let other = theirsById[key] {
                result.append(same(element, original) ? other : element)
            } else if !same(element, original) {
                result.append(element)
            }
        }
        for (index, element) in theirs.enumerated() {
            let key = id(element)
            guard !mineIds.contains(key), baseById[key] == nil else {
                continue
            }
            var position = 0
            for earlier in theirs[..<index].reversed() {
                let earlierKey = id(earlier)
                if let found = result.firstIndex(where: { id($0) == earlierKey }) {
                    position = found + 1
                    break
                }
            }
            result.insert(element, at: position)
        }
        return result
    }
}
