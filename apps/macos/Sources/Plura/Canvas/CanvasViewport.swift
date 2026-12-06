import CoreGraphics
import Foundation

nonisolated struct CanvasViewport: Equatable, Sendable {
    static let minimumScale: CGFloat = 0.1
    static let maximumScale: CGFloat = 4
    static let zoomStep: CGFloat = 1.25

    var origin: CGPoint
    var scale: CGFloat

    init(origin: CGPoint = .zero, scale: CGFloat = 1) {
        self.origin = origin
        self.scale = Self.clamped(scale)
    }

    static func clamped(_ scale: CGFloat) -> CGFloat {
        min(max(scale, minimumScale), maximumScale)
    }

    func viewPoint(_ world: CGPoint) -> CGPoint {
        CGPoint(x: (world.x - origin.x) * scale, y: (world.y - origin.y) * scale)
    }

    func worldPoint(_ view: CGPoint) -> CGPoint {
        CGPoint(x: view.x / scale + origin.x, y: view.y / scale + origin.y)
    }

    func viewRect(_ world: CGRect) -> CGRect {
        let topLeft = viewPoint(world.origin)
        return CGRect(x: topLeft.x, y: topLeft.y, width: world.width * scale, height: world.height * scale)
    }

    func worldRect(_ view: CGRect) -> CGRect {
        let topLeft = worldPoint(view.origin)
        return CGRect(x: topLeft.x, y: topLeft.y, width: view.width / scale, height: view.height / scale)
    }

    func visibleWorldRect(in size: CGSize) -> CGRect {
        worldRect(CGRect(origin: .zero, size: size))
    }

    var transform: CGAffineTransform {
        CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: -origin.x * scale, ty: -origin.y * scale)
    }

    func panned(byViewDelta delta: CGVector) -> CanvasViewport {
        var copy = self
        copy.origin.x -= delta.dx / scale
        copy.origin.y -= delta.dy / scale
        return copy
    }

    func zoomed(to newScale: CGFloat, anchoredAt viewAnchor: CGPoint) -> CanvasViewport {
        let worldAnchor = worldPoint(viewAnchor)
        let clamped = Self.clamped(newScale)
        return CanvasViewport(
            origin: CGPoint(x: worldAnchor.x - viewAnchor.x / clamped, y: worldAnchor.y - viewAnchor.y / clamped),
            scale: clamped
        )
    }

    func centered(on world: CGPoint, in size: CGSize) -> CanvasViewport {
        CanvasViewport(
            origin: CGPoint(x: world.x - size.width / 2 / scale, y: world.y - size.height / 2 / scale),
            scale: scale
        )
    }

    static func fitting(
        _ world: CGRect,
        in size: CGSize,
        padding: CGFloat = 64,
        maximumScale: CGFloat = 1
    ) -> CanvasViewport {
        let availableWidth = max(size.width - padding * 2, 1)
        let availableHeight = max(size.height - padding * 2, 1)
        let fitScale = min(
            availableWidth / max(world.width, 1),
            availableHeight / max(world.height, 1),
            maximumScale
        )
        return CanvasViewport(scale: fitScale).centered(on: world.center, in: size)
    }

    static let readableScale: CGFloat = 0.7

    static func opening(_ world: CGRect, in size: CGSize, padding: CGFloat = 80) -> CanvasViewport {
        let fitted = fitting(world, in: size, padding: padding, maximumScale: 1)
        guard fitted.scale < readableScale else {
            return fitted
        }
        let visibleWidth = size.width / readableScale
        let visibleHeight = size.height / readableScale
        let inset = padding / readableScale
        let originX = world.width + inset * 2 <= visibleWidth
            ? world.midX - visibleWidth / 2
            : world.minX - inset
        let originY = world.height + inset * 2 <= visibleHeight
            ? world.midY - visibleHeight / 2
            : world.minY - inset
        return CanvasViewport(origin: CGPoint(x: originX, y: originY), scale: readableScale)
    }

    func revealing(_ world: CGRect, in size: CGSize, margin: CGFloat = 48) -> CanvasViewport {
        let visible = visibleWorldRect(in: size).insetBy(dx: margin / scale, dy: margin / scale)
        if visible.contains(world) {
            return self
        }
        if world.width * scale > size.width - margin * 2 || world.height * scale > size.height - margin * 2 {
            return Self.fitting(world, in: size, padding: margin, maximumScale: scale)
        }
        return centered(on: world.center, in: size)
    }

    static func interpolate(from start: CanvasViewport, to end: CanvasViewport, progress: CGFloat, size: CGSize) -> CanvasViewport {
        let startCenter = start.worldPoint(CGPoint(x: size.width / 2, y: size.height / 2))
        let endCenter = end.worldPoint(CGPoint(x: size.width / 2, y: size.height / 2))
        let logScale = log(start.scale) + (log(end.scale) - log(start.scale)) * progress
        let center = CGPoint(
            x: startCenter.x + (endCenter.x - startCenter.x) * progress,
            y: startCenter.y + (endCenter.y - startCenter.y) * progress
        )
        return CanvasViewport(scale: exp(logScale)).centered(on: center, in: size)
    }
}
