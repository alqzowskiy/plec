import AppKit
import QuartzCore

enum CanvasLayers {
    static var inertActions: [String: any CAAction] {
        let none = NSNull()
        let keys = [
            "position", "bounds", "frame", "contents", "hidden", "opacity", "transform", "path",
            "backgroundColor", "borderColor", "borderWidth", "cornerRadius", "lineWidth", "strokeColor",
            "fillColor", "sublayers", "onOrderIn", "onOrderOut", "zPosition", "instanceCount",
            "instanceTransform", "contentsScale", "lineDashPattern", "anchorPoint",
        ]
        return Dictionary(uniqueKeysWithValues: keys.map { ($0, none as any CAAction) })
    }

    static func plain() -> CALayer {
        let layer = CALayer()
        layer.actions = inertActions
        return layer
    }

    static func shape() -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.actions = inertActions
        return layer
    }

    static func replicator() -> CAReplicatorLayer {
        let layer = CAReplicatorLayer()
        layer.actions = inertActions
        return layer
    }

    static func appear(_ layer: CALayer, delay: CFTimeInterval = 0) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let grow = CASpringAnimation(perceptualDuration: 0.24, bounce: 0)
        grow.keyPath = "transform.scale"
        grow.fromValue = 0.94
        grow.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [fade, grow]
        group.duration = 0.24
        group.beginTime = CACurrentMediaTime() + delay
        group.fillMode = .backwards
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "appear")
    }

    static func pulse(_ layer: CALayer) {
        let animation = CAKeyframeAnimation(keyPath: "transform.scale")
        animation.values = [1, 1.035, 1]
        animation.keyTimes = [0, 0.4, 1]
        animation.duration = 0.25
        animation.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        layer.add(animation, forKey: "pulse")
    }
}

final class CardLayerHandle {
    let container = CanvasLayers.plain()
    let face = CanvasLayers.plain()
    let ring = CanvasLayers.plain()
    var nodeId: String?
    var renderedFace: CardFace?
    var renderedBucket: CGFloat = 0
    var renderedDark: Bool?
    var sceneVersion = -1
    var frame = CGRect.null
    var zIndex = -1
    private var ringState: (selected: Bool, highlighted: Bool, scale: CGFloat)?

    init() {
        face.contentsGravity = .resize
        face.magnificationFilter = .linear
        face.minificationFilter = .trilinear
        ring.isHidden = true
        container.addSublayer(face)
        container.addSublayer(ring)
    }

    var hasImage: Bool {
        face.contents != nil
    }

    func place(_ frame: CGRect) {
        if frame.size != self.frame.size {
            container.bounds = CGRect(origin: .zero, size: frame.size)
            face.frame = container.bounds.insetBy(dx: -CardRenderer.shadowMargin, dy: -CardRenderer.shadowMargin)
            ringState = nil
        }
        container.position = frame.center
        self.frame = frame
    }

    func showImage(_ image: CGImage, face cardFace: CardFace, bucket: CGFloat, isDark: Bool) {
        face.contents = image
        renderedFace = cardFace
        renderedBucket = bucket
        renderedDark = isDark
        container.backgroundColor = nil
        container.borderWidth = 0
    }

    func showPlaceholder(palette: CanvasPalette) {
        face.contents = nil
        renderedFace = nil
        container.backgroundColor = palette.cardFill
        container.cornerRadius = CardRenderer.cornerRadius
        container.borderColor = palette.cardBorder
        container.borderWidth = 1
    }

    func updateRing(selected: Bool, highlighted: Bool, scale: CGFloat, palette: CanvasPalette) {
        if let state = ringState, state.selected == selected, state.highlighted == highlighted, state.scale == scale {
            return
        }
        ringState = (selected, highlighted, scale)
        guard selected || highlighted else {
            ring.isHidden = true
            return
        }
        let gap = 3 / scale
        ring.isHidden = false
        ring.frame = container.bounds.insetBy(dx: -gap, dy: -gap)
        ring.cornerRadius = CardRenderer.cornerRadius + gap
        ring.borderWidth = 2 / scale
        ring.borderColor = selected ? palette.accent : palette.accent.copy(alpha: 0.5)
        ring.backgroundColor = highlighted && !selected ? palette.accentFill : nil
    }

    func invalidateRing() {
        ringState = nil
    }

    func prepareForReuse() {
        nodeId = nil
        renderedFace = nil
        renderedDark = nil
        sceneVersion = -1
        face.contents = nil
        ring.isHidden = true
        ringState = nil
        frame = .null
        zIndex = -1
        container.removeAllAnimations()
        container.isHidden = false
    }
}

final class SectionLayerHandle {
    let body = CanvasLayers.plain()
    let label = CanvasLayers.plain()
    var frame = CGRect.null
    var labelKey: LabelImageKey?
    var labelSize = CGSize.zero
    var sceneVersion = -1
    var styleKey: SectionStyleKey?

    init() {
        body.cornerRadius = Metrics.cornerLarge
        label.contentsGravity = .resize
        body.addSublayer(label)
    }

    func place(_ frame: CGRect) {
        if frame.size != self.frame.size {
            body.bounds = CGRect(origin: .zero, size: frame.size)
        }
        body.position = frame.center
        self.frame = frame
        placeLabel()
    }

    func setLabel(image: CGImage?, size: CGSize, key: LabelImageKey?) {
        label.contents = image
        labelSize = size
        labelKey = key
        placeLabel()
    }

    private func placeLabel() {
        let width = min(labelSize.width, max(frame.width - 4, 0))
        label.frame = CGRect(x: 2, y: -labelSize.height - 5, width: width, height: labelSize.height)
        label.contentsRect = CGRect(x: 0, y: 0, width: labelSize.width > 0 ? width / labelSize.width : 1, height: 1)
    }
}

struct SectionStyleKey: Equatable {
    var color: String?
    var selected: Bool
    var highlighted: Bool
    var scale: CGFloat
    var isDark: Bool
}

struct LabelImageKey: Hashable {
    var text: String
    var color: String?
    var isEdge: Bool
    var bucket: CGFloat
    var isDark: Bool
}

struct CardImageKey: Hashable {
    var face: CardFace
    var bucket: CGFloat
    var isDark: Bool
}

struct EdgeGeometryKey: Equatable {
    var source: CGRect
    var target: CGRect
    var fromSide: String?
    var toSide: String?
}

struct EdgeStyleKey: Equatable {
    var color: String?
    var selected: Bool
    var lineWidth: CGFloat
    var isDark: Bool
}

final class EdgeLayerHandle {
    let container = CanvasLayers.plain()
    let line = CanvasLayers.shape()
    let head = CanvasLayers.shape()
    let label = CanvasLayers.plain()
    var geometryKey: EdgeGeometryKey?
    var styleKey: EdgeStyleKey?
    var labelKey: LabelImageKey?

    init() {
        line.fillColor = nil
        line.lineCap = .round
        line.lineJoin = .round
        head.lineJoin = .round
        label.contentsGravity = .resize
        label.isHidden = true
        container.addSublayer(line)
        container.addSublayer(head)
        container.addSublayer(label)
    }

    func setContentsScale(_ scale: CGFloat) {
        line.contentsScale = scale
        head.contentsScale = scale
    }

    func apply(curve: EdgeCurve) {
        line.path = curve.linePath
        head.path = curve.headPath
    }

    func applyStyle(color: CGColor, lineWidth: CGFloat) {
        line.strokeColor = color
        line.lineWidth = lineWidth
        head.fillColor = color
        head.strokeColor = color
        head.lineWidth = lineWidth * 0.6
    }
}

final class CanvasDotGrid {
    static let baseSpacing: CGFloat = 24
    static let minimumScreenSpacing: CGFloat = 16
    static let dotSize: CGFloat = 1.6

    let layer = CanvasLayers.replicator()
    private let row = CanvasLayers.replicator()
    private let dot = CanvasLayers.plain()

    init() {
        dot.cornerRadius = Self.dotSize / 2
        row.addSublayer(dot)
        layer.addSublayer(row)
    }

    func setColor(_ color: CGColor) {
        dot.backgroundColor = color
    }

    func update(viewport: CanvasViewport, size: CGSize) {
        var worldSpacing = Self.baseSpacing
        while worldSpacing * viewport.scale < Self.minimumScreenSpacing {
            worldSpacing *= 2
        }
        let spacing = worldSpacing * viewport.scale
        var firstX = ((viewport.origin.x / worldSpacing).rounded(.up) * worldSpacing - viewport.origin.x) * viewport.scale
        var firstY = ((viewport.origin.y / worldSpacing).rounded(.up) * worldSpacing - viewport.origin.y) * viewport.scale
        if firstX < Self.dotSize {
            firstX += spacing
        }
        if firstY < Self.dotSize {
            firstY += spacing
        }
        layer.frame = CGRect(origin: .zero, size: size)
        row.frame = CGRect(origin: .zero, size: size)
        row.instanceCount = Int(size.width / spacing) + 2
        row.instanceTransform = CATransform3DMakeTranslation(spacing, 0, 0)
        layer.instanceCount = Int(size.height / spacing) + 2
        layer.instanceTransform = CATransform3DMakeTranslation(0, spacing, 0)
        dot.frame = CGRect(
            x: firstX - Self.dotSize / 2,
            y: firstY - Self.dotSize / 2,
            width: Self.dotSize,
            height: Self.dotSize
        )
        dot.opacity = Float(min(1, max(0.6, viewport.scale * 1.6)))
    }
}

final class ConnectorHandlesLayer {
    static let diameter: CGFloat = 9

    let layer = CanvasLayers.plain()
    private var dots: [CanvasSide: CAShapeLayer] = [:]

    init() {
        for side in CanvasSide.allCases {
            let dot = CanvasLayers.shape()
            dot.lineWidth = 1.5
            layer.addSublayer(dot)
            dots[side] = dot
        }
        layer.isHidden = true
    }

    func setContentsScale(_ scale: CGFloat) {
        for dot in dots.values {
            dot.contentsScale = scale
        }
    }

    func show(centers: [CanvasSide: CGPoint], active: CanvasSide?, palette: CanvasPalette) {
        layer.isHidden = false
        for (side, dot) in dots {
            guard let center = centers[side] else {
                dot.isHidden = true
                continue
            }
            let diameter = side == active ? Self.diameter + 3 : Self.diameter
            dot.isHidden = false
            dot.path = CGPath(ellipseIn: CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter), transform: nil)
            dot.fillColor = side == active ? palette.accent : palette.cardFill
            dot.strokeColor = palette.accent
        }
    }

    func hide() {
        layer.isHidden = true
    }
}

final class CanvasLayerHostView: NSView {
    let rootLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        rootLayer.isGeometryFlipped = true
        rootLayer.actions = CanvasLayers.inertActions
        rootLayer.masksToBounds = true
        layer = rootLayer
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override var isFlipped: Bool {
        true
    }
}
