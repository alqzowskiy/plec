import CoreGraphics
import PluraCore
import Testing

@testable import Plura

@Suite
struct CanvasViewportTests {
    @Test
    func worldAndViewPointsRoundTrip() {
        let viewport = CanvasViewport(origin: CGPoint(x: -120, y: 40), scale: 1.5)
        let world = CGPoint(x: 37, y: -12)
        let back = viewport.worldPoint(viewport.viewPoint(world))
        #expect(abs(back.x - world.x) < 0.0001)
        #expect(abs(back.y - world.y) < 0.0001)
    }

    @Test
    func zoomKeepsTheAnchorPointUnderThePointer() {
        let viewport = CanvasViewport(origin: CGPoint(x: 10, y: 20), scale: 1)
        let anchor = CGPoint(x: 300, y: 200)
        let before = viewport.worldPoint(anchor)
        let zoomed = viewport.zoomed(to: 2.5, anchoredAt: anchor)
        let after = zoomed.worldPoint(anchor)
        #expect(zoomed.scale == 2.5)
        #expect(abs(before.x - after.x) < 0.0001)
        #expect(abs(before.y - after.y) < 0.0001)
    }

    @Test
    func zoomIsClampedToTheSupportedRange() {
        let viewport = CanvasViewport()
        #expect(viewport.zoomed(to: 100, anchoredAt: .zero).scale == CanvasViewport.maximumScale)
        #expect(viewport.zoomed(to: 0.001, anchoredAt: .zero).scale == CanvasViewport.minimumScale)
    }

    @Test
    func panMovesContentWithTheFingers() {
        let viewport = CanvasViewport(origin: .zero, scale: 2)
        let panned = viewport.panned(byViewDelta: CGVector(dx: 40, dy: -20))
        #expect(panned.origin == CGPoint(x: -20, y: 10))
    }

    @Test
    func fittingCentersTheContentAndNeverZoomsPastTheLimit() {
        let content = CGRect(x: 1000, y: 1000, width: 200, height: 100)
        let size = CGSize(width: 800, height: 600)
        let fitted = CanvasViewport.fitting(content, in: size, padding: 40, maximumScale: 1)
        #expect(fitted.scale == 1)
        let center = fitted.viewPoint(content.center)
        #expect(abs(center.x - 400) < 0.001)
        #expect(abs(center.y - 300) < 0.001)

        let large = CGRect(x: 0, y: 0, width: 4000, height: 1000)
        let shrunk = CanvasViewport.fitting(large, in: size, padding: 40)
        #expect(abs(shrunk.scale - 720 / 4000) < 0.0001)
    }

    @Test
    func openingKeepsCardsReadableOnWideBoards() {
        let size = CGSize(width: 1200, height: 800)
        let small = CGRect(x: 0, y: 0, width: 900, height: 500)
        #expect(CanvasViewport.opening(small, in: size) == CanvasViewport.fitting(small, in: size, padding: 80, maximumScale: 1))

        let wide = CGRect(x: -1000, y: -320, width: 2300, height: 640)
        let opened = CanvasViewport.opening(wide, in: size)
        #expect(opened.scale == CanvasViewport.readableScale)
        let corner = opened.viewPoint(CGPoint(x: wide.minX, y: wide.minY))
        #expect(abs(corner.x - 80) < 0.001)
        let middle = opened.viewPoint(CGPoint(x: wide.minX, y: wide.midY))
        #expect(abs(middle.y - 400) < 0.001)
    }

    @Test
    func revealingLeavesVisibleItemsAlone() {
        let viewport = CanvasViewport(origin: .zero, scale: 1)
        let size = CGSize(width: 800, height: 600)
        let visible = CGRect(x: 100, y: 100, width: 100, height: 100)
        #expect(viewport.revealing(visible, in: size) == viewport)
        let hidden = CGRect(x: 2000, y: 2000, width: 100, height: 100)
        let revealed = viewport.revealing(hidden, in: size)
        #expect(revealed.visibleWorldRect(in: size).contains(hidden))
    }

    @Test
    func interpolationStartsAndEndsAtTheEndpoints() {
        let size = CGSize(width: 800, height: 600)
        let start = CanvasViewport(origin: .zero, scale: 1)
        let end = CanvasViewport(origin: CGPoint(x: 500, y: 300), scale: 0.5)
        let first = CanvasViewport.interpolate(from: start, to: end, progress: 0, size: size)
        let last = CanvasViewport.interpolate(from: start, to: end, progress: 1, size: size)
        #expect(abs(first.origin.x - start.origin.x) < 0.001)
        #expect(abs(last.origin.x - end.origin.x) < 0.001)
        #expect(abs(last.scale - end.scale) < 0.0001)
    }
}

@Suite
struct EdgeRoutingTests {
    let left = CGRect(x: 0, y: 0, width: 100, height: 60)

    @Test
    func horizontalNeighboursConnectRightToLeft() {
        let right = CGRect(x: 300, y: 20, width: 100, height: 60)
        let sides = EdgeRouting.preferredSides(from: left, to: right)
        #expect(sides.from == .right)
        #expect(sides.to == .left)
        let reversed = EdgeRouting.preferredSides(from: right, to: left)
        #expect(reversed.from == .left)
        #expect(reversed.to == .right)
    }

    @Test
    func verticalNeighboursConnectBottomToTop() {
        let below = CGRect(x: 20, y: 300, width: 100, height: 60)
        let sides = EdgeRouting.preferredSides(from: left, to: below)
        #expect(sides.from == .bottom)
        #expect(sides.to == .top)
    }

    @Test
    func facingSideFollowsTheDominantDirection() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        #expect(EdgeRouting.facingSide(of: rect, toward: CGPoint(x: 500, y: 60)) == .right)
        #expect(EdgeRouting.facingSide(of: rect, toward: CGPoint(x: 100, y: -300)) == .top)
        #expect(EdgeRouting.facingSide(of: rect, toward: CGPoint(x: -10, y: 50)) == .left)
        #expect(EdgeRouting.facingSide(of: rect, toward: CGPoint(x: 120, y: 400)) == .bottom)
    }

    @Test
    func newEdgeKeepsTheHandleSideAndFacesTheSource() {
        let target = CGRect(x: 400, y: 300, width: 100, height: 60)
        let sides = EdgeRouting.sidesForNewEdge(from: left, side: .bottom, to: target)
        #expect(sides.from == .bottom)
        #expect(sides.to == .left || sides.to == .top)
    }

    @Test
    func storedSidesAreUsedWhenPresent() {
        let right = CGRect(x: 300, y: 0, width: 100, height: 60)
        let edge = CanvasSamples.edge("e", from: "a", to: "b", fromSide: "top", toSide: "top")
        let sides = EdgeRouting.resolvedSides(for: edge, source: left, target: right)
        #expect(sides.from == .top)
        #expect(sides.to == .top)
        let automatic = EdgeRouting.resolvedSides(for: CanvasSamples.edge("e", from: "a", to: "b"), source: left, target: right)
        #expect(automatic.from == .right)
        #expect(automatic.to == .left)
    }

    @Test
    func sidesStopFacingWhenTheTargetMovesBehind() {
        let edge = CanvasSamples.edge("e", from: "a", to: "b", fromSide: "right", toSide: "left")
        let ahead = CGRect(x: 300, y: 0, width: 100, height: 60)
        let behind = CGRect(x: -400, y: 0, width: 100, height: 60)
        #expect(EdgeRouting.storedSidesStillFace(edge, source: left, target: ahead))
        #expect(!EdgeRouting.storedSidesStillFace(edge, source: left, target: behind))
    }
}

@Suite
struct EdgeCurveTests {
    @Test
    func curveStartsAtTheSourceAnchorAndEndsAtTheTip() {
        let curve = EdgeCurve(from: CGPoint(x: 100, y: 30), fromSide: .right, to: CGPoint(x: 300, y: 50), toSide: .left)
        #expect(curve.point(at: 0) == CGPoint(x: 100, y: 30))
        #expect(curve.tip == CGPoint(x: 300, y: 50))
        #expect(curve.end == CGPoint(x: 300 - EdgeCurve.headLength, y: 50))
        #expect(curve.control1.x > curve.start.x)
        #expect(curve.control2.x < curve.end.x)
    }

    @Test
    func distanceIsSmallOnTheCurveAndLargeAwayFromIt() {
        let curve = EdgeCurve(from: CGPoint(x: 0, y: 0), fromSide: .right, to: CGPoint(x: 400, y: 0), toSide: .left)
        #expect(curve.distance(to: curve.midpoint) < 0.5)
        #expect(curve.distance(to: CGPoint(x: 200, y: 80)) > 40)
    }

    @Test
    func boundsContainTheWholeCurve() {
        let curve = EdgeCurve(from: CGPoint(x: 0, y: 0), fromSide: .bottom, to: CGPoint(x: 300, y: 200), toSide: .left)
        for step in 0...20 {
            #expect(curve.bounds.contains(curve.point(at: CGFloat(step) / 20)))
        }
        #expect(curve.bounds.contains(curve.tip))
    }

    @Test
    func curveFollowsMovedEndpoints() {
        let edge = CanvasSamples.edge("e", from: "a", to: "b")
        let source = CGRect(x: 0, y: 0, width: 100, height: 60)
        let target = CGRect(x: 300, y: 0, width: 100, height: 60)
        let before = EdgeCurve.between(source: source, target: target, edge: edge)
        let after = EdgeCurve.between(source: source, target: target.offsetBy(dx: 50, dy: 100), edge: edge)
        #expect(before.tip == CGPoint(x: 300, y: 30))
        #expect(after.tip == CGPoint(x: 350, y: 130))
    }
}
