import CoreGraphics
import PluraCore

struct CanvasScene {
    var nodes: [BoardNode] = []
    var frames: [CGRect] = []
    var faces: [CardFace?] = []
    var indexById: [String: Int] = [:]
    var sectionIndices: [Int] = []
    var cardIndices: [Int] = []
    var edges: [BoardEdge] = []
    var edgeIndexById: [String: Int] = [:]
    var edgesByNode: [String: [Int]] = [:]
    var edgeEndpoints: [(from: Int, to: Int)?] = []
    var edgeLabels: [String] = []
    var version = 0

    init() {}

    init(content: BoardContent, draft: BoardNode?, version: Int) {
        self.version = version
        nodes = content.nodes
        if let draft {
            if draft.isSection {
                nodes.insert(draft, at: 0)
            } else {
                nodes.append(draft)
            }
        }
        frames = nodes.map(\.frame)
        faces = nodes.map { $0.isSection ? nil : CardFace(node: $0) }
        indexById.reserveCapacity(nodes.count)
        for (index, node) in nodes.enumerated() {
            indexById[node.id] = index
            if node.isSection {
                sectionIndices.append(index)
            } else {
                cardIndices.append(index)
            }
        }
        sectionIndices.sort { frames[$0].area > frames[$1].area }
        edges = content.edges
        edgeEndpoints.reserveCapacity(edges.count)
        edgeLabels.reserveCapacity(edges.count)
        for (index, edge) in edges.enumerated() {
            edgeIndexById[edge.id] = index
            if let from = indexById[edge.fromNode], let to = indexById[edge.toNode] {
                edgeEndpoints.append((from, to))
            } else {
                edgeEndpoints.append(nil)
            }
            edgeLabels.append(edge.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            edgesByNode[edge.fromNode, default: []].append(index)
            if edge.toNode != edge.fromNode {
                edgesByNode[edge.toNode, default: []].append(index)
            }
        }
    }

    func node(_ id: String) -> BoardNode? {
        indexById[id].map { nodes[$0] }
    }
}

enum CanvasInteraction {
    case idle
    case pressing(PressSession)
    case moving(MoveSession)
    case resizing(ResizeSession)
    case selecting(BandSession)
    case connecting(ConnectSession)
    case panning(last: CGPoint)

    var isIdle: Bool {
        if case .idle = self {
            return true
        }
        return false
    }
}

struct PressSession {
    var nodeId: String
    var startView: CGPoint
    var startWorld: CGPoint
    var wasSelected: Bool
    var extending: Bool
}

struct MoveSession {
    var ids: Set<String>
    var startFrames: [String: CGRect]
    var startBounds: CGRect
    var startWorld: CGPoint
    var candidates: [CGRect]
    var offset = CGVector.zero
}

struct ResizeSession {
    var nodeId: String
    var handle: ResizeHandle
    var startFrame: CGRect
    var startWorld: CGPoint
    var candidates: [CGRect]
    var minimumSize: CGSize
    var frame: CGRect
}

struct BandSession {
    var startWorld: CGPoint
    var currentWorld: CGPoint
    var base: CanvasSelection

    var rect: CGRect {
        CGRect(spanning: startWorld, currentWorld)
    }
}

struct ConnectSession {
    var sourceId: String
    var side: CanvasSide
    var currentWorld: CGPoint
    var targetId: String?
}

struct ViewportAnimation {
    var from: CanvasViewport
    var to: CanvasViewport
    var start: CFTimeInterval
    var duration: CFTimeInterval
}
