import CoreGraphics
import PluraCore

nonisolated enum CanvasSide: String, CaseIterable, Sendable {
    case top
    case right
    case bottom
    case left

    init?(storageName: String?) {
        guard let storageName, let side = CanvasSide(rawValue: storageName) else { return nil }
        self = side
    }

    var outward: CGVector {
        switch self {
        case .top: CGVector(dx: 0, dy: -1)
        case .right: CGVector(dx: 1, dy: 0)
        case .bottom: CGVector(dx: 0, dy: 1)
        case .left: CGVector(dx: -1, dy: 0)
        }
    }

    var opposite: CanvasSide {
        switch self {
        case .top: .bottom
        case .right: .left
        case .bottom: .top
        case .left: .right
        }
    }

    func anchor(on rect: CGRect) -> CGPoint {
        switch self {
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        }
    }
}

nonisolated extension CGPoint {
    func offset(by vector: CGVector, scaledBy factor: CGFloat = 1) -> CGPoint {
        CGPoint(x: x + vector.dx * factor, y: y + vector.dy * factor)
    }

    func distance(to other: CGPoint) -> CGFloat {
        hypot(other.x - x, other.y - y)
    }
}

nonisolated extension CGRect {
    var center: CGPoint {
        CGPoint(x: midX, y: midY)
    }

    var area: CGFloat {
        width * height
    }

    func offsetBy(_ vector: CGVector) -> CGRect {
        offsetBy(dx: vector.dx, dy: vector.dy)
    }

    func containsInclusive(_ point: CGPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    init(spanning first: CGPoint, _ second: CGPoint) {
        self.init(
            x: min(first.x, second.x),
            y: min(first.y, second.y),
            width: abs(first.x - second.x),
            height: abs(first.y - second.y)
        )
    }
}

nonisolated enum EdgeRouting {
    static func preferredSides(from source: CGRect, to target: CGRect) -> (from: CanvasSide, to: CanvasSide) {
        let dx = target.midX - source.midX
        let dy = target.midY - source.midY
        let horizontalGap = max(target.minX - source.maxX, source.minX - target.maxX)
        let verticalGap = max(target.minY - source.maxY, source.minY - target.maxY)
        let prefersHorizontal: Bool
        if horizontalGap > 0 || verticalGap > 0 {
            prefersHorizontal = horizontalGap >= verticalGap
        } else {
            let horizontalReach = max(source.width + target.width, 1)
            let verticalReach = max(source.height + target.height, 1)
            prefersHorizontal = abs(dx) / horizontalReach >= abs(dy) / verticalReach
        }
        if prefersHorizontal {
            return dx >= 0 ? (.right, .left) : (.left, .right)
        }
        return dy >= 0 ? (.bottom, .top) : (.top, .bottom)
    }

    static func facingSide(of rect: CGRect, toward point: CGPoint) -> CanvasSide {
        let normalizedX = (point.x - rect.midX) / max(rect.width / 2, 1)
        let normalizedY = (point.y - rect.midY) / max(rect.height / 2, 1)
        if abs(normalizedX) >= abs(normalizedY) {
            return normalizedX >= 0 ? .right : .left
        }
        return normalizedY >= 0 ? .bottom : .top
    }

    static func side(_ side: CanvasSide, of rect: CGRect, faces point: CGPoint) -> Bool {
        let anchor = side.anchor(on: rect)
        let direction = side.outward
        return (point.x - anchor.x) * direction.dx + (point.y - anchor.y) * direction.dy > 0
    }

    static func resolvedSides(for edge: BoardEdge, source: CGRect, target: CGRect) -> (from: CanvasSide, to: CanvasSide) {
        let preferred = preferredSides(from: source, to: target)
        return (
            CanvasSide(storageName: edge.fromSide) ?? preferred.from,
            CanvasSide(storageName: edge.toSide) ?? preferred.to
        )
    }

    static func sidesForNewEdge(from source: CGRect, side: CanvasSide?, to target: CGRect) -> (from: CanvasSide, to: CanvasSide) {
        guard let side else { return preferredSides(from: source, to: target) }
        return (side, facingSide(of: target, toward: side.anchor(on: source)))
    }

    static func storedSidesStillFace(_ edge: BoardEdge, source: CGRect, target: CGRect) -> Bool {
        let fromFaces = CanvasSide(storageName: edge.fromSide).map {
            self.side($0, of: source, faces: target.center)
        } ?? true
        let toFaces = CanvasSide(storageName: edge.toSide).map {
            self.side($0, of: target, faces: source.center)
        } ?? true
        return fromFaces && toFaces
    }
}

nonisolated struct EdgeCurve: Equatable, Sendable {
    static let headLength: CGFloat = 9
    static let headHalfWidth: CGFloat = 4.5

    let start: CGPoint
    let control1: CGPoint
    let control2: CGPoint
    let end: CGPoint
    let tip: CGPoint
    let toSide: CanvasSide

    init(from start: CGPoint, fromSide: CanvasSide, to tip: CGPoint, toSide: CanvasSide) {
        let end = tip.offset(by: toSide.outward, scaledBy: Self.headLength)
        let reach = min(max(start.distance(to: end) * 0.42, 28), 160)
        self.start = start
        self.control1 = start.offset(by: fromSide.outward, scaledBy: reach)
        self.control2 = end.offset(by: toSide.outward, scaledBy: reach)
        self.end = end
        self.tip = tip
        self.toSide = toSide
    }

    func point(at t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u
        let b = 3 * u * u * t
        let c = 3 * u * t * t
        let d = t * t * t
        return CGPoint(
            x: a * start.x + b * control1.x + c * control2.x + d * end.x,
            y: a * start.y + b * control1.y + c * control2.y + d * end.y
        )
    }

    var midpoint: CGPoint {
        point(at: 0.5)
    }

    var bounds: CGRect {
        let minX = min(start.x, control1.x, control2.x, end.x, tip.x)
        let maxX = max(start.x, control1.x, control2.x, end.x, tip.x)
        let minY = min(start.y, control1.y, control2.y, end.y, tip.y)
        let maxY = max(start.y, control1.y, control2.y, end.y, tip.y)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .insetBy(dx: -Self.headHalfWidth, dy: -Self.headHalfWidth)
    }

    func distance(to point: CGPoint, samples: Int = 32) -> CGFloat {
        var best = CGFloat.greatestFiniteMagnitude
        var previous = start
        for step in 1...samples {
            let current = self.point(at: CGFloat(step) / CGFloat(samples))
            best = min(best, Self.distance(from: point, toSegment: previous, current))
            previous = current
        }
        best = min(best, Self.distance(from: point, toSegment: end, tip))
        return best
    }

    var linePath: CGPath {
        let path = CGMutablePath()
        path.move(to: start)
        path.addCurve(to: end, control1: control1, control2: control2)
        return path
    }

    var headPath: CGPath {
        let direction = toSide.outward
        let normal = CGVector(dx: -direction.dy, dy: direction.dx)
        let base = end
        let path = CGMutablePath()
        path.move(to: tip)
        path.addLine(to: base.offset(by: normal, scaledBy: Self.headHalfWidth))
        path.addLine(to: base.offset(by: normal, scaledBy: -Self.headHalfWidth))
        path.closeSubpath()
        return path
    }

    static func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lengthSquared = abx * abx + aby * aby
        guard lengthSquared > 0 else { return point.distance(to: a) }
        let t = max(0, min(1, ((point.x - a.x) * abx + (point.y - a.y) * aby) / lengthSquared))
        return point.distance(to: CGPoint(x: a.x + abx * t, y: a.y + aby * t))
    }

    static func between(source: CGRect, target: CGRect, edge: BoardEdge) -> EdgeCurve {
        let sides = EdgeRouting.resolvedSides(for: edge, source: source, target: target)
        return EdgeCurve(
            from: sides.from.anchor(on: source),
            fromSide: sides.from,
            to: sides.to.anchor(on: target),
            toSide: sides.to
        )
    }
}
