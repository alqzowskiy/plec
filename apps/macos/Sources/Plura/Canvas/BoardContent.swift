import CoreGraphics
import PluraCore

nonisolated struct BoardContent: Equatable, Sendable {
    var nodes: [BoardNode]
    var edges: [BoardEdge]

    init(nodes: [BoardNode] = [], edges: [BoardEdge] = []) {
        self.nodes = nodes
        self.edges = edges
    }

    init(document: BoardDocument) {
        self.init(nodes: document.nodes, edges: document.edges)
    }

    var withoutCards: BoardContent {
        BoardContent(nodes: nodes.map(\.withoutCard), edges: edges)
    }

    var nodeIds: Set<String> {
        Set(nodes.map(\.id))
    }

    var edgeIds: Set<String> {
        Set(edges.map(\.id))
    }

    var isEmpty: Bool {
        nodes.isEmpty && edges.isEmpty
    }

    func node(withId id: String) -> BoardNode? {
        nodes.first { $0.id == id }
    }

    func edge(withId id: String) -> BoardEdge? {
        edges.first { $0.id == id }
    }

    func mergingCards(from fresher: BoardContent) -> BoardContent {
        var cards: [String: BoardCard] = [:]
        for node in fresher.nodes {
            if let card = node.card {
                cards[node.id] = card
            }
        }
        guard !cards.isEmpty else { return self }
        var merged = self
        for index in merged.nodes.indices {
            if let card = cards[merged.nodes[index].id] {
                merged.nodes[index].card = card
            }
        }
        return merged
    }

    func existingObjectNode(objectId: String, path: String) -> BoardNode? {
        nodes.first { node in
            node.kind == .object && (node.objectId == objectId || node.file == path)
        }
    }

    func bounds(of ids: Set<String>) -> CGRect? {
        nodes.lazy.filter { ids.contains($0.id) }.map(\.frame).reduce(nil) { partial, frame in
            partial.map { $0.union(frame) } ?? frame
        }
    }

    var contentBounds: CGRect? {
        nodes.lazy.map(\.frame).reduce(nil) { partial, frame in
            partial.map { $0.union(frame) } ?? frame
        }
    }
}

nonisolated extension BoardNode {
    var frame: CGRect {
        get {
            CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height))
        }
        set {
            x = Int64(newValue.minX.rounded())
            y = Int64(newValue.minY.rounded())
            width = Int64(max(newValue.width, 1).rounded())
            height = Int64(max(newValue.height, 1).rounded())
        }
    }

    var center: CGPoint {
        CGPoint(x: frame.midX, y: frame.midY)
    }

    var isSection: Bool {
        kind == .section
    }

    var withoutCard: BoardNode {
        var copy = self
        copy.card = nil
        return copy
    }
}

nonisolated struct CanvasSelection: Equatable, Sendable {
    var nodeIds: Set<String> = []
    var edgeIds: Set<String> = []

    static let empty = CanvasSelection()

    init(nodeIds: Set<String> = [], edgeIds: Set<String> = []) {
        self.nodeIds = nodeIds
        self.edgeIds = edgeIds
    }

    var isEmpty: Bool {
        nodeIds.isEmpty && edgeIds.isEmpty
    }

    var count: Int {
        nodeIds.count + edgeIds.count
    }

    func contains(node id: String) -> Bool {
        nodeIds.contains(id)
    }

    func contains(edge id: String) -> Bool {
        edgeIds.contains(id)
    }

    func restricted(to content: BoardContent) -> CanvasSelection {
        CanvasSelection(
            nodeIds: nodeIds.intersection(content.nodeIds),
            edgeIds: edgeIds.intersection(content.edgeIds)
        )
    }
}
