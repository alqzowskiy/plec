import CoreGraphics
import PluraCore

nonisolated enum CanvasHitTarget: Equatable, Sendable {
    case connector(String, CanvasSide)
    case resize(String, ResizeHandle)
    case node(String)
    case sectionLabel(String)
    case edgeLabel(String)
    case edge(String)
    case empty

    var nodeId: String? {
        switch self {
        case .connector(let id, _), .resize(let id, _), .node(let id), .sectionLabel(let id): id
        case .edgeLabel, .edge, .empty: nil
        }
    }

    var edgeId: String? {
        switch self {
        case .edgeLabel(let id), .edge(let id): id
        default: nil
        }
    }
}

nonisolated struct EdgeHitShape: Equatable, Sendable {
    var id: String
    var curve: EdgeCurve
    var labelFrame: CGRect?
}

nonisolated struct CanvasHitTestScene: Sendable {
    var nodes: [BoardNode]
    var frames: [CGRect]
    var sectionLabelFrames: [String: CGRect] = [:]
    var edges: [EdgeHitShape] = []
    var connectorNodeId: String?
    var scale: CGFloat = 1
}

nonisolated enum CanvasHitTesting {
    static let connectorOffset: CGFloat = 14
    static let connectorRadius: CGFloat = 9
    static let resizeTolerance: CGFloat = 5
    static let edgeTolerance: CGFloat = 6

    static func connectorCenter(for side: CanvasSide, on frame: CGRect, scale: CGFloat) -> CGPoint {
        side.anchor(on: frame).offset(by: side.outward, scaledBy: connectorOffset / scale)
    }

    static func resizeHandle(at point: CGPoint, on frame: CGRect, tolerance: CGFloat) -> ResizeHandle? {
        let reach = min(tolerance, min(frame.width, frame.height) / 4)
        guard point.x >= frame.minX - reach, point.x <= frame.maxX + reach,
              point.y >= frame.minY - reach, point.y <= frame.maxY + reach
        else { return nil }
        var handle: ResizeHandle = []
        if abs(point.x - frame.minX) <= reach {
            handle.insert(.left)
        } else if abs(point.x - frame.maxX) <= reach {
            handle.insert(.right)
        }
        if abs(point.y - frame.minY) <= reach {
            handle.insert(.top)
        } else if abs(point.y - frame.maxY) <= reach {
            handle.insert(.bottom)
        }
        return handle.isEmpty ? nil : handle
    }

    static func hitTest(_ point: CGPoint, in scene: CanvasHitTestScene) -> CanvasHitTarget {
        let scale = max(scene.scale, 0.0001)
        if let connectorId = scene.connectorNodeId,
           let index = scene.nodes.firstIndex(where: { $0.id == connectorId }) {
            for side in CanvasSide.allCases {
                let center = connectorCenter(for: side, on: scene.frames[index], scale: scale)
                if point.distance(to: center) <= connectorRadius / scale {
                    return .connector(connectorId, side)
                }
            }
        }
        let tolerance = resizeTolerance / scale
        for index in scene.nodes.indices.reversed() where !scene.nodes[index].isSection {
            if let target = nodeTarget(point, index: index, scene: scene, tolerance: tolerance) {
                return target
            }
        }
        for edge in scene.edges.reversed() {
            if let label = edge.labelFrame, label.containsInclusive(point) {
                return .edgeLabel(edge.id)
            }
        }
        let edgeReach = edgeTolerance / scale
        for edge in scene.edges.reversed() where edge.curve.bounds.insetBy(dx: -edgeReach, dy: -edgeReach).contains(point) {
            if edge.curve.distance(to: point) <= edgeReach {
                return .edge(edge.id)
            }
        }
        for (id, frame) in scene.sectionLabelFrames where frame.containsInclusive(point) {
            return .sectionLabel(id)
        }
        let sections = scene.nodes.indices
            .filter { scene.nodes[$0].isSection }
            .sorted { scene.frames[$0].area < scene.frames[$1].area }
        for index in sections {
            if let target = nodeTarget(point, index: index, scene: scene, tolerance: tolerance) {
                return target
            }
        }
        return .empty
    }

    private static func nodeTarget(_ point: CGPoint, index: Int, scene: CanvasHitTestScene, tolerance: CGFloat) -> CanvasHitTarget? {
        let frame = scene.frames[index]
        let id = scene.nodes[index].id
        if let handle = resizeHandle(at: point, on: frame, tolerance: tolerance) {
            return .resize(id, handle)
        }
        if frame.containsInclusive(point) {
            return .node(id)
        }
        return nil
    }

    static func nodesIntersecting(_ band: CGRect, nodes: [BoardNode], frames: [CGRect]) -> Set<String> {
        var result: Set<String> = []
        for index in nodes.indices {
            let frame = frames[index]
            let selected = nodes[index].isSection ? band.contains(frame) : band.intersects(frame)
            if selected {
                result.insert(nodes[index].id)
            }
        }
        return result
    }
}
