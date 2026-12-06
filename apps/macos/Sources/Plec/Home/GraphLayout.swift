import CoreGraphics
import Foundation

nonisolated enum GraphLayout {
    static let idealLinkLength: CGFloat = 70
    static let defaultIterations = 240
    private static let goldenAngle: CGFloat = 2.399_963_229_728_653
    private static let gravity: CGFloat = 0.035
    private static let smallestDistance: CGFloat = 0.5

    static func startingPositions(nodeCount: Int) -> [CGPoint] {
        (0..<nodeCount).map { index in
            let radius = idealLinkLength * 0.45 * CGFloat(index).squareRoot()
            let angle = CGFloat(index) * goldenAngle
            return CGPoint(x: radius * cos(angle), y: radius * sin(angle))
        }
    }

    static func positions(
        nodeCount: Int,
        links: [(Int, Int)],
        iterations: Int = defaultIterations
    ) -> [CGPoint] {
        var positions = startingPositions(nodeCount: nodeCount)
        guard nodeCount > 1, iterations > 0 else {
            return positions
        }
        let validLinks = links.filter { link in
            link.0 != link.1 && (0..<nodeCount).contains(link.0) && (0..<nodeCount).contains(link.1)
        }
        let repulsion = idealLinkLength * idealLinkLength
        let startingTemperature = idealLinkLength * 1.6
        var shifts = [CGPoint](repeating: .zero, count: nodeCount)
        for iteration in 0..<iterations {
            for index in 0..<nodeCount {
                shifts[index] = CGPoint(
                    x: -positions[index].x * gravity,
                    y: -positions[index].y * gravity
                )
            }
            for first in 0..<(nodeCount - 1) {
                for second in (first + 1)..<nodeCount {
                    let deltaX = positions[first].x - positions[second].x
                    let deltaY = positions[first].y - positions[second].y
                    let distance = max((deltaX * deltaX + deltaY * deltaY).squareRoot(), smallestDistance)
                    let push = repulsion / (distance * distance)
                    let pushX = deltaX / distance * push
                    let pushY = deltaY / distance * push
                    shifts[first].x += pushX
                    shifts[first].y += pushY
                    shifts[second].x -= pushX
                    shifts[second].y -= pushY
                }
            }
            for (source, target) in validLinks {
                let deltaX = positions[source].x - positions[target].x
                let deltaY = positions[source].y - positions[target].y
                let distance = max((deltaX * deltaX + deltaY * deltaY).squareRoot(), smallestDistance)
                let pull = distance / idealLinkLength
                let pullX = deltaX / distance * pull * distance * 0.5
                let pullY = deltaY / distance * pull * distance * 0.5
                shifts[source].x -= pullX
                shifts[source].y -= pullY
                shifts[target].x += pullX
                shifts[target].y += pullY
            }
            let temperature = startingTemperature * (1 - CGFloat(iteration) / CGFloat(iterations))
            for index in 0..<nodeCount {
                let length = (shifts[index].x * shifts[index].x + shifts[index].y * shifts[index].y)
                    .squareRoot()
                guard length > 0 else {
                    continue
                }
                let limited = min(length, temperature)
                positions[index].x += shifts[index].x / length * limited
                positions[index].y += shifts[index].y / length * limited
            }
        }
        return positions
    }

    static func bounds(of positions: [CGPoint]) -> CGRect {
        guard let first = positions.first else {
            return .zero
        }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for position in positions.dropFirst() {
            minX = min(minX, position.x)
            maxX = max(maxX, position.x)
            minY = min(minY, position.y)
            maxY = max(maxY, position.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func fittingScale(for bounds: CGRect, in size: CGSize, padding: CGFloat) -> CGFloat {
        let available = CGSize(
            width: max(size.width - padding * 2, 1),
            height: max(size.height - padding * 2, 1)
        )
        guard bounds.width > 0 || bounds.height > 0 else {
            return 1
        }
        let horizontal = bounds.width > 0 ? available.width / bounds.width : .greatestFiniteMagnitude
        let vertical = bounds.height > 0 ? available.height / bounds.height : .greatestFiniteMagnitude
        return min(min(horizontal, vertical), 2.2)
    }
}
