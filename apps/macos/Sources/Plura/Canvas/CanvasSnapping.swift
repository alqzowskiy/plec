import CoreGraphics

nonisolated struct AlignmentGuide: Equatable, Sendable {
    enum Orientation: Sendable {
        case vertical
        case horizontal
    }

    var orientation: Orientation
    var position: CGFloat
    var start: CGFloat
    var end: CGFloat
}

nonisolated struct ResizeHandle: OptionSet, Hashable, Sendable {
    let rawValue: Int

    static let left = ResizeHandle(rawValue: 1 << 0)
    static let right = ResizeHandle(rawValue: 1 << 1)
    static let top = ResizeHandle(rawValue: 1 << 2)
    static let bottom = ResizeHandle(rawValue: 1 << 3)

    func resizing(_ frame: CGRect, by delta: CGVector, minimumSize: CGSize) -> CGRect {
        var minX = frame.minX
        var maxX = frame.maxX
        var minY = frame.minY
        var maxY = frame.maxY
        if contains(.left) {
            minX = min(frame.minX + delta.dx, maxX - minimumSize.width)
        }
        if contains(.right) {
            maxX = max(frame.maxX + delta.dx, minX + minimumSize.width)
        }
        if contains(.top) {
            minY = min(frame.minY + delta.dy, maxY - minimumSize.height)
        }
        if contains(.bottom) {
            maxY = max(frame.maxY + delta.dy, minY + minimumSize.height)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

nonisolated struct MoveSnap: Equatable, Sendable {
    var offset: CGVector
    var guides: [AlignmentGuide]
}

nonisolated enum CanvasSnapping {
    static let gridSize: CGFloat = 8
    static let screenThreshold: CGFloat = 6

    static func gridValue(_ value: CGFloat) -> CGFloat {
        (value / gridSize).rounded() * gridSize
    }

    static func gridPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: gridValue(point.x), y: gridValue(point.y))
    }

    static func horizontalLines(of rect: CGRect) -> [CGFloat] {
        [rect.minX, rect.midX, rect.maxX]
    }

    static func verticalLines(of rect: CGRect) -> [CGFloat] {
        [rect.minY, rect.midY, rect.maxY]
    }

    static func snapMove(
        _ moving: CGRect,
        against candidates: [CGRect],
        threshold: CGFloat,
        snapsToGrid: Bool
    ) -> MoveSnap {
        let dx = closestAdjustment(
            moving: horizontalLines(of: moving),
            targets: candidates.flatMap(horizontalLines(of:)),
            threshold: threshold
        ) ?? (snapsToGrid ? gridValue(moving.minX) - moving.minX : 0)
        let dy = closestAdjustment(
            moving: verticalLines(of: moving),
            targets: candidates.flatMap(verticalLines(of:)),
            threshold: threshold
        ) ?? (snapsToGrid ? gridValue(moving.minY) - moving.minY : 0)
        let offset = CGVector(dx: dx, dy: dy)
        return MoveSnap(offset: offset, guides: guides(for: moving.offsetBy(offset), against: candidates))
    }

    static func snapResize(
        _ frame: CGRect,
        handle: ResizeHandle,
        against candidates: [CGRect],
        threshold: CGFloat,
        snapsToGrid: Bool,
        minimumSize: CGSize
    ) -> (frame: CGRect, guides: [AlignmentGuide]) {
        let xTargets = candidates.flatMap(horizontalLines(of:))
        let yTargets = candidates.flatMap(verticalLines(of:))
        var minX = frame.minX
        var maxX = frame.maxX
        var minY = frame.minY
        var maxY = frame.maxY
        func snapped(_ value: CGFloat, targets: [CGFloat]) -> CGFloat {
            if let adjustment = closestAdjustment(moving: [value], targets: targets, threshold: threshold) {
                return value + adjustment
            }
            return snapsToGrid ? gridValue(value) : value
        }
        if handle.contains(.left) {
            minX = min(snapped(minX, targets: xTargets), maxX - minimumSize.width)
        }
        if handle.contains(.right) {
            maxX = max(snapped(maxX, targets: xTargets), minX + minimumSize.width)
        }
        if handle.contains(.top) {
            minY = min(snapped(minY, targets: yTargets), maxY - minimumSize.height)
        }
        if handle.contains(.bottom) {
            maxY = max(snapped(maxY, targets: yTargets), minY + minimumSize.height)
        }
        let result = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let movingEdges = guides(for: result, against: candidates).filter { guide in
            switch guide.orientation {
            case .vertical:
                (handle.contains(.left) && abs(guide.position - result.minX) < 0.5)
                    || (handle.contains(.right) && abs(guide.position - result.maxX) < 0.5)
            case .horizontal:
                (handle.contains(.top) && abs(guide.position - result.minY) < 0.5)
                    || (handle.contains(.bottom) && abs(guide.position - result.maxY) < 0.5)
            }
        }
        return (result, movingEdges)
    }

    static func closestAdjustment(moving: [CGFloat], targets: [CGFloat], threshold: CGFloat) -> CGFloat? {
        var best: CGFloat?
        for value in moving {
            for target in targets {
                let adjustment = target - value
                if abs(adjustment) <= threshold, abs(adjustment) < abs(best ?? .greatestFiniteMagnitude) {
                    best = adjustment
                }
            }
        }
        return best
    }

    static func guides(for rect: CGRect, against candidates: [CGRect], tolerance: CGFloat = 0.5) -> [AlignmentGuide] {
        var vertical: [CGFloat: (start: CGFloat, end: CGFloat)] = [:]
        var horizontal: [CGFloat: (start: CGFloat, end: CGFloat)] = [:]
        for candidate in candidates {
            for line in horizontalLines(of: rect) where horizontalLines(of: candidate).contains(where: { abs($0 - line) < tolerance }) {
                let span = vertical[line] ?? (rect.minY, rect.maxY)
                vertical[line] = (min(span.start, candidate.minY), max(span.end, candidate.maxY))
            }
            for line in verticalLines(of: rect) where verticalLines(of: candidate).contains(where: { abs($0 - line) < tolerance }) {
                let span = horizontal[line] ?? (rect.minX, rect.maxX)
                horizontal[line] = (min(span.start, candidate.minX), max(span.end, candidate.maxX))
            }
        }
        let verticalGuides = vertical.map { AlignmentGuide(orientation: .vertical, position: $0.key, start: $0.value.start, end: $0.value.end) }
        let horizontalGuides = horizontal.map { AlignmentGuide(orientation: .horizontal, position: $0.key, start: $0.value.start, end: $0.value.end) }
        return (verticalGuides + horizontalGuides).sorted { ($0.orientation == .vertical ? 0 : 1, $0.position) < ($1.orientation == .vertical ? 0 : 1, $1.position) }
    }
}
