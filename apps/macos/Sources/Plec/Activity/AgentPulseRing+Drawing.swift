import SwiftUI

extension AgentPulseRing {
    func stroke(around center: CGPoint, radius: CGFloat, tint: Color, in context: inout GraphicsContext) {
        let ringRadius = radius + spread
        let ring = Path(
            ellipseIn: CGRect(
                x: center.x - ringRadius,
                y: center.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
        )
        context.stroke(ring, with: .color(tint.opacity(opacity)), lineWidth: lineWidth)
    }
}
