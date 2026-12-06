import AppKit
import PluraCore
import UniformTypeIdentifiers

nonisolated struct BoardFragment: Codable, Equatable, Sendable {
    struct Card: Codable, Equatable, Sendable {
        var id: String
        var typeName: String
        var title: String
        var preview: String
    }

    struct Node: Codable, Equatable, Sendable {
        var id: String
        var kind: String
        var x: Int64
        var y: Int64
        var width: Int64
        var height: Int64
        var color: String?
        var text: String?
        var file: String?
        var url: String?
        var label: String?
        var objectId: String?
        var stage: String?
        var card: Card?
    }

    struct Edge: Codable, Equatable, Sendable {
        var id: String
        var fromNode: String
        var toNode: String
        var fromSide: String?
        var toSide: String?
        var label: String?
        var color: String?
    }

    var nodes: [Node]
    var edges: [Edge]

    static let pasteboardType = NSPasteboard.PasteboardType("io.github.alqzowskiy.plura.board-fragment")

    init(nodes: [Node], edges: [Edge]) {
        self.nodes = nodes
        self.edges = edges
    }

    init(content: BoardContent, selection: CanvasSelection) {
        let nodeIds = selection.nodeIds
        nodes = content.nodes.filter { nodeIds.contains($0.id) }.map(Node.init)
        edges = content.edges
            .filter { nodeIds.contains($0.fromNode) && nodeIds.contains($0.toNode) }
            .map(Edge.init)
    }

    var isEmpty: Bool {
        nodes.isEmpty
    }

    var bounds: CGRect? {
        nodes.map { CGRect(x: CGFloat($0.x), y: CGFloat($0.y), width: CGFloat($0.width), height: CGFloat($0.height)) }
            .reduce(nil) { partial, frame in partial.map { $0.union(frame) } ?? frame }
    }

    func instantiated(offset: CGVector, makeId: () -> String) -> BoardContent {
        var idMap: [String: String] = [:]
        for node in nodes {
            idMap[node.id] = makeId()
        }
        let dx = Int64(offset.dx.rounded())
        let dy = Int64(offset.dy.rounded())
        let boardNodes = nodes.compactMap { node -> BoardNode? in
            guard let id = idMap[node.id] else { return nil }
            var boardNode = node.boardNode
            boardNode.id = id
            boardNode.x += dx
            boardNode.y += dy
            return boardNode
        }
        let boardEdges = edges.compactMap { edge -> BoardEdge? in
            guard let from = idMap[edge.fromNode], let to = idMap[edge.toNode] else { return nil }
            var boardEdge = edge.boardEdge
            boardEdge.id = makeId()
            boardEdge.fromNode = from
            boardEdge.toNode = to
            return boardEdge
        }
        return BoardContent(nodes: boardNodes, edges: boardEdges)
    }

    var plainText: String {
        nodes.compactMap { node in
            switch node.kind {
            case "text": node.text
            case "section": node.label
            case "link": node.url
            default: node.card?.title ?? node.file
            }
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    func write(to pasteboard: NSPasteboard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        pasteboard.clearContents()
        pasteboard.declareTypes([Self.pasteboardType, .string], owner: nil)
        pasteboard.setData(data, forType: Self.pasteboardType)
        pasteboard.setString(plainText, forType: .string)
    }

    static func read(from pasteboard: NSPasteboard) -> BoardFragment? {
        guard let data = pasteboard.data(forType: pasteboardType) else { return nil }
        return try? JSONDecoder().decode(BoardFragment.self, from: data)
    }
}

nonisolated extension BoardFragment.Node {
    init(_ node: BoardNode) {
        self.init(
            id: node.id,
            kind: node.kind.storageName,
            x: node.x,
            y: node.y,
            width: node.width,
            height: node.height,
            color: node.color,
            text: node.text,
            file: node.file,
            url: node.url,
            label: node.label,
            objectId: node.objectId,
            stage: node.stage,
            card: node.card.map {
                BoardFragment.Card(id: $0.id, typeName: $0.objectType.storageName, title: $0.title, preview: $0.preview)
            }
        )
    }

    var boardNode: BoardNode {
        BoardNode(
            id: id,
            kind: BoardNodeKind(storageName: kind) ?? .file,
            x: x,
            y: y,
            width: width,
            height: height,
            color: color,
            text: text,
            file: file,
            url: url,
            label: label,
            objectId: objectId,
            stage: stage,
            card: card.map {
                BoardCard(id: $0.id, objectType: ObjectType(storageName: $0.typeName) ?? .paper, title: $0.title, preview: $0.preview)
            }
        )
    }
}

nonisolated extension BoardFragment.Edge {
    init(_ edge: BoardEdge) {
        self.init(
            id: edge.id,
            fromNode: edge.fromNode,
            toNode: edge.toNode,
            fromSide: edge.fromSide,
            toSide: edge.toSide,
            label: edge.label,
            color: edge.color
        )
    }

    var boardEdge: BoardEdge {
        BoardEdge(id: id, fromNode: fromNode, toNode: toNode, fromSide: fromSide, toSide: toSide, label: label, color: color)
    }
}

nonisolated extension BoardNodeKind {
    var storageName: String {
        switch self {
        case .object: "object"
        case .text: "text"
        case .link: "link"
        case .section: "section"
        case .file: "file"
        }
    }

    init?(storageName: String) {
        switch storageName {
        case "object": self = .object
        case "text": self = .text
        case "link": self = .link
        case "section": self = .section
        case "file": self = .file
        default: return nil
        }
    }
}

nonisolated enum ObjectDropReading {
    static let pasteboardType = NSPasteboard.PasteboardType(UTType.pluraObject.identifier)

    static func offersObjects(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [pasteboardType]) != nil
    }

    static func payloads(from pasteboard: NSPasteboard) -> [ObjectDragPayload] {
        let items = pasteboard.pasteboardItems ?? []
        let fromItems = items.compactMap { item in
            item.data(forType: pasteboardType).flatMap(decode)
        }
        if !fromItems.isEmpty {
            return fromItems
        }
        return pasteboard.data(forType: pasteboardType).flatMap(decode).map { [$0] } ?? []
    }

    static func decode(_ data: Data) -> ObjectDragPayload? {
        if let payload = try? JSONDecoder().decode(ObjectDragPayload.self, from: data) {
            return payload
        }
        return try? PropertyListDecoder().decode(ObjectDragPayload.self, from: data)
    }
}
