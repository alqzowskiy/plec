import CoreGraphics
import PluraCore

nonisolated extension BoardContent {
    mutating func translateNodes(_ ids: Set<String>, by offset: CGVector) {
        let dx = Int64(offset.dx.rounded())
        let dy = Int64(offset.dy.rounded())
        guard dx != 0 || dy != 0 else { return }
        for index in nodes.indices where ids.contains(nodes[index].id) {
            nodes[index].x += dx
            nodes[index].y += dy
        }
    }

    mutating func setFrames(_ frames: [String: CGRect]) {
        for index in nodes.indices {
            if let frame = frames[nodes[index].id] {
                nodes[index].frame = frame
            }
        }
    }

    mutating func bringToFront(_ ids: Set<String>) {
        let moving = nodes.filter { ids.contains($0.id) && !$0.isSection }
        guard !moving.isEmpty else { return }
        let movingIds = Set(moving.map(\.id))
        nodes = nodes.filter { !movingIds.contains($0.id) } + moving
    }

    mutating func removeNodes(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        nodes.removeAll { ids.contains($0.id) }
        edges.removeAll { ids.contains($0.fromNode) || ids.contains($0.toNode) }
    }

    mutating func removeEdges(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        edges.removeAll { ids.contains($0.id) }
    }

    mutating func remove(_ selection: CanvasSelection) {
        removeEdges(selection.edgeIds)
        removeNodes(selection.nodeIds)
    }

    mutating func updateNode(_ id: String, _ change: (inout BoardNode) -> Void) {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return }
        change(&nodes[index])
    }

    mutating func updateEdge(_ id: String, _ change: (inout BoardEdge) -> Void) {
        guard let index = edges.firstIndex(where: { $0.id == id }) else { return }
        change(&edges[index])
    }

    mutating func insertSection(_ section: BoardNode) {
        nodes.insert(section, at: 0)
    }

    mutating func reverseEdge(_ id: String) {
        updateEdge(id) { edge in
            swap(&edge.fromNode, &edge.toNode)
            swap(&edge.fromSide, &edge.toSide)
        }
    }

    mutating func setColor(_ color: String?, nodes nodeIds: Set<String>, edges edgeIds: Set<String>) {
        for index in nodes.indices where nodeIds.contains(nodes[index].id) {
            nodes[index].color = color
        }
        for index in edges.indices where edgeIds.contains(edges[index].id) {
            edges[index].color = color
        }
    }

    mutating func refreshEdgeSides(touching ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var frames: [String: CGRect] = [:]
        for node in nodes {
            frames[node.id] = node.frame
        }
        for index in edges.indices {
            let edge = edges[index]
            guard ids.contains(edge.fromNode) || ids.contains(edge.toNode),
                  edge.fromNode != edge.toNode,
                  edge.fromSide != nil || edge.toSide != nil,
                  let source = frames[edge.fromNode],
                  let target = frames[edge.toNode],
                  !EdgeRouting.storedSidesStillFace(edge, source: source, target: target)
            else { continue }
            let preferred = EdgeRouting.preferredSides(from: source, to: target)
            edges[index].fromSide = preferred.from.rawValue
            edges[index].toSide = preferred.to.rawValue
        }
    }

    func edgeExists(from source: String, to target: String) -> Bool {
        edges.contains { $0.fromNode == source && $0.toNode == target }
    }
}

nonisolated enum CanvasColorChoice: String, CaseIterable, Sendable {
    case red = "1"
    case orange = "2"
    case yellow = "3"
    case green = "4"
    case cyan = "5"
    case purple = "6"
}

nonisolated struct BoardNodeFactory: Sendable {
    let metrics: BoardMetrics
    let makeId: @Sendable () -> String

    init(metrics: BoardMetrics, makeId: @escaping @Sendable () -> String) {
        self.metrics = metrics
        self.makeId = makeId
    }

    static var live: BoardNodeFactory {
        BoardNodeFactory(metrics: boardMetrics(), makeId: { newBoardElementId() })
    }

    var noteSize: CGSize {
        CGSize(width: CGFloat(metrics.textCardWidth), height: CGFloat(metrics.textCardHeight))
    }

    var objectSize: CGSize {
        CGSize(width: CGFloat(metrics.objectCardWidth), height: CGFloat(metrics.objectCardHeight))
    }

    var sectionSize: CGSize {
        CGSize(width: CGFloat(metrics.sectionWidth), height: CGFloat(metrics.sectionHeight))
    }

    func frame(of size: CGSize, centeredAt center: CGPoint) -> CGRect {
        let origin = CanvasSnapping.gridPoint(CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
        return CGRect(origin: origin, size: size)
    }

    func note(centeredAt center: CGPoint, text: String = "") -> BoardNode {
        var node = BoardNode(
            id: makeId(), kind: .text, x: 0, y: 0, width: 0, height: 0,
            color: nil, text: text, file: nil, url: nil, label: nil,
            objectId: nil, stage: nil, card: nil
        )
        node.frame = frame(of: noteSize, centeredAt: center)
        return node
    }

    func section(frame: CGRect, label: String?) -> BoardNode {
        var node = BoardNode(
            id: makeId(), kind: .section, x: 0, y: 0, width: 0, height: 0,
            color: nil, text: nil, file: nil, url: nil, label: label,
            objectId: nil, stage: nil, card: nil
        )
        node.frame = frame
        return node
    }

    func section(centeredAt center: CGPoint, label: String?) -> BoardNode {
        section(frame: frame(of: sectionSize, centeredAt: center), label: label)
    }

    func sectionFrame(enclosing frames: [CGRect]) -> CGRect? {
        guard let first = frames.first else { return nil }
        let union = frames.dropFirst().reduce(first) { $0.union($1) }
        let padding = CGFloat(metrics.sectionPadding)
        let padded = union.insetBy(dx: -padding, dy: -padding)
        let grid = CanvasSnapping.gridSize
        let minX = (padded.minX / grid).rounded(.down) * grid
        let minY = (padded.minY / grid).rounded(.down) * grid
        let maxX = (padded.maxX / grid).rounded(.up) * grid
        let maxY = (padded.maxY / grid).rounded(.up) * grid
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    func objectCard(for payload: ObjectDragPayload, centeredAt center: CGPoint) -> BoardNode {
        var node = BoardNode(
            id: makeId(), kind: .object, x: 0, y: 0, width: 0, height: 0,
            color: nil, text: nil, file: payload.path, url: nil, label: nil,
            objectId: payload.id, stage: nil,
            card: BoardCard(id: payload.id, objectType: payload.objectType, title: payload.title, preview: payload.preview)
        )
        node.frame = frame(of: objectSize, centeredAt: center)
        return node
    }

    func edge(from source: String, side fromSide: CanvasSide, to target: String, side toSide: CanvasSide) -> BoardEdge {
        BoardEdge(
            id: makeId(), fromNode: source, toNode: target,
            fromSide: fromSide.rawValue, toSide: toSide.rawValue,
            label: nil, color: nil
        )
    }

    func dropPositions(count: Int, around center: CGPoint) -> [CGPoint] {
        let columns = max(1, Int(Double(count).squareRoot().rounded(.up)))
        let stepX = objectSize.width + CGFloat(metrics.cardGap)
        let stepY = objectSize.height + CGFloat(metrics.cardGap)
        let rows = (count + columns - 1) / columns
        let originX = center.x - CGFloat(columns - 1) * stepX / 2
        let originY = center.y - CGFloat(rows - 1) * stepY / 2
        return (0..<count).map { index in
            CGPoint(x: originX + CGFloat(index % columns) * stepX, y: originY + CGFloat(index / columns) * stepY)
        }
    }
}
