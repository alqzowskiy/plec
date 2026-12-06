import CoreGraphics
import Foundation
import PluraCore
import Testing

@testable import Plura

@Suite
struct GraphTests {
    private func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
    }

    @Test
    func layoutIsFiniteAndRepeatable() {
        let links = [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5)]
        let first = GraphLayout.positions(nodeCount: 12, links: links)
        let second = GraphLayout.positions(nodeCount: 12, links: links)
        #expect(first == second)
        #expect(first.count == 12)
        #expect(first.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    @Test
    func linkedNodesEndUpCloserThanUnlinkedOnes() {
        let chain = (0..<9).map { ($0, $0 + 1) }
        let positions = GraphLayout.positions(nodeCount: 20, links: chain)
        let linked = chain.map { distance(positions[$0.0], positions[$0.1]) }
        let averageLinked = linked.reduce(0, +) / CGFloat(linked.count)
        var unlinked: [CGFloat] = []
        for first in 10..<20 {
            for second in (first + 1)..<20 {
                unlinked.append(distance(positions[first], positions[second]))
            }
        }
        let averageUnlinked = unlinked.reduce(0, +) / CGFloat(unlinked.count)
        #expect(averageLinked < averageUnlinked)
    }

    @Test
    func nodesDoNotCollapseOntoEachOther() {
        let positions = GraphLayout.positions(nodeCount: 60, links: [(0, 1), (0, 2), (0, 3)])
        var closest = CGFloat.infinity
        for first in positions.indices {
            for second in positions.indices where second > first {
                closest = min(closest, distance(positions[first], positions[second]))
            }
        }
        #expect(closest > 8)
    }

    @Test
    func degenerateInputIsHandled() {
        #expect(GraphLayout.positions(nodeCount: 0, links: []).isEmpty)
        #expect(GraphLayout.positions(nodeCount: 1, links: [(0, 0), (0, 7)]).count == 1)
        #expect(GraphLayout.bounds(of: []) == .zero)
        let scale = GraphLayout.fittingScale(
            for: CGRect(x: 0, y: 0, width: 0, height: 0),
            in: CGSize(width: 300, height: 200),
            padding: 20
        )
        #expect(scale == 1)
    }

    @Test
    func sceneMapsEdgesToNodesAndFindsTheNodeUnderThePointer() {
        let node = { (id: String, degree: UInt32) in
            GraphNode(id: id, objectType: .paper, title: id, degree: degree)
        }
        let data = GraphData(
            nodes: [node("a", 2), node("b", 1), node("c", 1)],
            edges: [
                GraphEdge(source: "a", target: "b", kind: "link"),
                GraphEdge(source: "b", target: "a", kind: "supports"),
                GraphEdge(source: "a", target: "c", kind: "direction"),
                GraphEdge(source: "a", target: "ghost", kind: "link"),
            ],
            totalNodes: 3
        )
        let scene = GraphScene(data: data)
        #expect(scene.links.count == 2)
        #expect(scene.neighbors[0] == [1, 2])
        #expect(scene.neighbors[1] == [0])

        let positions = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 0, y: 100)]
        let placement = Placement(
            positions: positions,
            size: CGSize(width: 400, height: 400),
            zoom: 1,
            pan: .zero,
            padding: 40
        )
        let first = placement.point(for: 0)
        #expect(placement.node(at: first, in: scene, slop: 4) == 0)
        #expect(placement.node(at: CGPoint(x: first.x + 60, y: first.y + 60), in: scene, slop: 4) == nil)
    }
}
