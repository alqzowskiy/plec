import CoreGraphics
import PluraCore
import Testing

@testable import Plura

@Suite
struct CanvasSnappingTests {
    @Test
    func gridSnapsToTheNearestMultiple() {
        #expect(CanvasSnapping.gridValue(13) == 16)
        #expect(CanvasSnapping.gridValue(11) == 8)
        #expect(CanvasSnapping.gridValue(-5) == -8)
    }

    @Test
    func moveSnapsToTheGridWhenNothingIsNearby() {
        let moving = CGRect(x: 13, y: 21, width: 100, height: 60)
        let snap = CanvasSnapping.snapMove(moving, against: [], threshold: 6, snapsToGrid: true)
        #expect(snap.offset == CGVector(dx: 3, dy: 3))
        #expect(snap.guides.isEmpty)
    }

    @Test
    func moveLeavesPositionAloneWithoutGridOrGuides() {
        let moving = CGRect(x: 13, y: 21, width: 100, height: 60)
        let snap = CanvasSnapping.snapMove(moving, against: [], threshold: 6, snapsToGrid: false)
        #expect(snap.offset == .zero)
    }

    @Test
    func alignmentGuideWinsOverTheGrid() {
        let neighbour = CGRect(x: 205, y: 300, width: 100, height: 60)
        let moving = CGRect(x: 203, y: 21, width: 100, height: 60)
        let snap = CanvasSnapping.snapMove(moving, against: [neighbour], threshold: 6, snapsToGrid: true)
        #expect(snap.offset.dx == 2)
        #expect(snap.offset.dy == 3)
        let vertical = snap.guides.filter { $0.orientation == .vertical }
        #expect(vertical.map(\.position).sorted() == [205, 255, 305])
        #expect(vertical.allSatisfy { $0.start == 24 && $0.end == 360 })
    }

    @Test
    func centersAlignToo() {
        let neighbour = CGRect(x: 0, y: 0, width: 200, height: 100)
        let moving = CGRect(x: 52, y: 300, width: 100, height: 40)
        let snap = CanvasSnapping.snapMove(moving, against: [neighbour], threshold: 6, snapsToGrid: false)
        #expect(snap.offset.dx == -2)
        #expect(snap.guides.contains { $0.orientation == .vertical && $0.position == 100 })
    }

    @Test
    func farItemsDoNotAttract() {
        let neighbour = CGRect(x: 500, y: 500, width: 100, height: 60)
        let moving = CGRect(x: 0, y: 0, width: 100, height: 60)
        let snap = CanvasSnapping.snapMove(moving, against: [neighbour], threshold: 6, snapsToGrid: false)
        #expect(snap.offset == .zero)
        #expect(snap.guides.isEmpty)
    }

    @Test
    func resizeMovesOnlyTheDraggedEdges() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let resized = ResizeHandle.bottom.union(.right).resizing(frame, by: CGVector(dx: 30, dy: -20), minimumSize: CGSize(width: 40, height: 40))
        #expect(resized == CGRect(x: 0, y: 0, width: 130, height: 80))
        let fromLeft = ResizeHandle.left.resizing(frame, by: CGVector(dx: 90, dy: 0), minimumSize: CGSize(width: 40, height: 40))
        #expect(fromLeft == CGRect(x: 60, y: 0, width: 40, height: 100))
    }

    @Test
    func resizeSnapsTheMovingEdgeToNeighboursAndGrid() {
        let neighbour = CGRect(x: 300, y: 0, width: 50, height: 50)
        let frame = CGRect(x: 0, y: 0, width: 297, height: 101)
        let result = CanvasSnapping.snapResize(
            frame,
            handle: [.right, .bottom],
            against: [neighbour],
            threshold: 6,
            snapsToGrid: true,
            minimumSize: CGSize(width: 40, height: 40)
        )
        #expect(result.frame == CGRect(x: 0, y: 0, width: 300, height: 104))
        #expect(result.guides.contains { $0.orientation == .vertical && $0.position == 300 })
    }
}

@Suite
struct SectionMembershipTests {
    @Test
    func cardBelongsToTheSmallestSectionContainingItsCenter() {
        let outer = CanvasSamples.section("outer", x: 0, y: 0, width: 1000, height: 1000)
        let inner = CanvasSamples.section("inner", x: 100, y: 100, width: 400, height: 400)
        let card = CanvasSamples.node("card", x: 150, y: 150, width: 100, height: 60)
        let outside = CanvasSamples.node("outside", x: 600, y: 600)
        let away = CanvasSamples.node("away", x: 2000, y: 2000)
        let owners = SectionMembership.owners(of: [outer, inner, card, outside, away])
        #expect(owners["card"] == "inner")
        #expect(owners["outside"] == "outer")
        #expect(owners["inner"] == "outer")
        #expect(owners["away"] == nil)
        #expect(owners["outer"] == nil)
    }

    @Test
    func cardHangingOverTheEdgeBelongsByItsCenter() {
        let section = CanvasSamples.section("s", x: 0, y: 0, width: 300, height: 300)
        let mostlyInside = CanvasSamples.node("in", x: 220, y: 20, width: 140, height: 60)
        let mostlyOutside = CanvasSamples.node("out", x: 260, y: 20, width: 140, height: 60)
        let owners = SectionMembership.owners(of: [section, mostlyInside, mostlyOutside])
        #expect(owners["in"] == "s")
        #expect(owners["out"] == nil)
    }

    @Test
    func membersIncludeNestedSectionsAndTheirCards() {
        let outer = CanvasSamples.section("outer", x: 0, y: 0, width: 1000, height: 1000)
        let inner = CanvasSamples.section("inner", x: 100, y: 100, width: 400, height: 400)
        let card = CanvasSamples.node("card", x: 150, y: 150)
        let loose = CanvasSamples.node("loose", x: 700, y: 700)
        let owners = SectionMembership.owners(of: [outer, inner, card, loose])
        #expect(SectionMembership.members(of: ["outer"], owners: owners) == ["inner", "card", "loose"])
        #expect(SectionMembership.members(of: ["inner"], owners: owners) == ["card"])
    }

    @Test
    func equalSectionsDoNotOwnEachOther() {
        let first = CanvasSamples.section("a", x: 0, y: 0, width: 300, height: 300)
        let second = CanvasSamples.section("b", x: 0, y: 0, width: 300, height: 300)
        let owners = SectionMembership.owners(of: [first, second])
        #expect(owners.isEmpty)
    }
}

@Suite
struct CanvasHitTestingTests {
    func scene(scale: CGFloat = 1, connector: String? = nil) -> CanvasHitTestScene {
        let section = CanvasSamples.section("section", x: 0, y: 0, width: 600, height: 400)
        let below = CanvasSamples.node("below", x: 40, y: 40, width: 200, height: 100)
        let above = CanvasSamples.node("above", x: 140, y: 80, width: 200, height: 100)
        let far = CanvasSamples.node("far", x: 1000, y: 40, width: 200, height: 100)
        let nodes = [section, below, above, far]
        let edge = CanvasSamples.edge("edge", from: "above", to: "far")
        let curve = EdgeCurve.between(source: above.frame, target: far.frame, edge: edge)
        return CanvasHitTestScene(
            nodes: nodes,
            frames: nodes.map(\.frame),
            sectionLabelFrames: ["section": CGRect(x: 0, y: -20, width: 80, height: 16)],
            edges: [EdgeHitShape(id: "edge", curve: curve, labelFrame: nil)],
            connectorNodeId: connector,
            scale: scale
        )
    }

    @Test
    func topmostCardWins() {
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 180, y: 110), in: scene()) == .node("above"))
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 80, y: 70), in: scene()) == .node("below"))
    }

    @Test
    func emptyAreaInsideASectionHitsTheSection() {
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 300, y: 330), in: scene()) == .node("section"))
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 20, y: -12), in: scene()) == .sectionLabel("section"))
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 3000, y: 3000), in: scene()) == .empty)
    }

    @Test
    func edgesOfACardResizeIt() {
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 339, y: 130), in: scene()) == .resize("above", .right))
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 341, y: 181), in: scene()) == .resize("above", [.right, .bottom]))
    }

    @Test
    func resizeToleranceShrinksWithZoom() {
        let zoomedIn = scene(scale: 4)
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 337, y: 130), in: zoomedIn) == .node("above"))
        #expect(CanvasHitTesting.hitTest(CGPoint(x: 339.5, y: 130), in: zoomedIn) == .resize("above", .right))
    }

    @Test
    func arrowsAreHitNearTheirCurve() {
        let hitScene = scene()
        let curve = hitScene.edges[0].curve
        #expect(CanvasHitTesting.hitTest(curve.midpoint, in: hitScene) == .edge("edge"))
    }

    @Test
    func connectorHandlesSitOutsideTheHoveredCard() {
        let hitScene = scene(connector: "far")
        let handle = CanvasHitTesting.connectorCenter(for: .right, on: CGRect(x: 1000, y: 40, width: 200, height: 100), scale: 1)
        #expect(CanvasHitTesting.hitTest(handle, in: hitScene) == .connector("far", .right))
        #expect(CanvasHitTesting.hitTest(handle, in: scene()) != .connector("far", .right))
    }

    @Test
    func rubberBandSelectsTouchedCardsButOnlyEnclosedSections() {
        let hitScene = scene()
        let band = CGRect(x: 100, y: 60, width: 60, height: 60)
        #expect(CanvasHitTesting.nodesIntersecting(band, nodes: hitScene.nodes, frames: hitScene.frames) == ["below", "above"])
        let wide = CGRect(x: -10, y: -10, width: 700, height: 500)
        #expect(CanvasHitTesting.nodesIntersecting(wide, nodes: hitScene.nodes, frames: hitScene.frames) == ["section", "below", "above"])
    }
}
