import PluraCore
import SwiftUI

nonisolated struct GraphScene: Sendable, Equatable {
    let nodes: [GraphNode]
    let links: [GraphLink]
    let neighbors: [Set<Int>]

    nonisolated struct GraphLink: Sendable, Equatable {
        let source: Int
        let target: Int
    }

    init(data: GraphData) {
        nodes = data.nodes
        var indexByID: [String: Int] = [:]
        for (index, node) in data.nodes.enumerated() {
            indexByID[node.id] = index
        }
        var seen: Set<[Int]> = []
        var collected: [GraphLink] = []
        var adjacency = [Set<Int>](repeating: [], count: data.nodes.count)
        for edge in data.edges {
            guard let source = indexByID[edge.source], let target = indexByID[edge.target],
                source != target, seen.insert([min(source, target), max(source, target)]).inserted
            else {
                continue
            }
            collected.append(GraphLink(source: source, target: target))
            adjacency[source].insert(target)
            adjacency[target].insert(source)
        }
        links = collected
        neighbors = adjacency
    }

    func radius(of index: Int) -> CGFloat {
        4 + CGFloat(min(nodes[index].degree, 14)) * 0.65
    }
}

struct GraphView: View {
    let data: GraphData
    let onOpen: (String) -> Void

    @State private var scene = GraphScene(data: GraphData(nodes: [], edges: [], totalNodes: 0))
    @State private var positions: [CGPoint] = []
    @State private var zoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panAtGestureStart: CGSize = .zero
    @State private var hovered: Int?

    private static let padding: CGFloat = 44
    private static let hitSlop: CGFloat = 7
    private static let labelZoomThreshold: CGFloat = 1.25
    private static let smallGraphNodeCount = 36
    private static let labelCharacterLimit = 26

    var body: some View {
        GeometryReader { proxy in
            let placement = Placement(
                positions: positions,
                size: proxy.size,
                zoom: zoom,
                pan: pan,
                padding: Self.padding
            )
            Canvas { context, _ in
                draw(in: &context, placement: placement)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        pan = CGSize(
                            width: panAtGestureStart.width + value.translation.width,
                            height: panAtGestureStart.height + value.translation.height
                        )
                    }
                    .onEnded { _ in
                        panAtGestureStart = pan
                    }
            )
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        zoom = min(max(zoomAtGestureStart * value.magnification, 0.3), 6)
                    }
                    .onEnded { _ in
                        zoomAtGestureStart = zoom
                    }
            )
            .gesture(
                SpatialTapGesture()
                    .onEnded { value in
                        if let index = placement.node(at: value.location, in: scene, slop: Self.hitSlop) {
                            onOpen(scene.nodes[index].id)
                        }
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hovered = placement.node(at: location, in: scene, slop: Self.hitSlop)
                case .ended:
                    hovered = nil
                }
            }
            .overlay(alignment: .bottomTrailing) {
                controls
                    .padding(12)
            }
            .overlay(alignment: .bottomLeading) {
                GraphLegend()
                    .padding(14)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text("Graph of \(scene.nodes.count) objects and \(scene.links.count) links")
        )
        .task(id: data) {
            await layOut()
        }
    }

    private var controls: some View {
        HStack(spacing: 2) {
            Button {
                setZoom(zoom / 1.3)
            } label: {
                Image(systemName: "minus")
            }
            .accessibilityLabel("Zoom Out")
            Button {
                withAnimation(Motion.gentle) {
                    zoom = 1
                    zoomAtGestureStart = 1
                    pan = .zero
                    panAtGestureStart = .zero
                }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityLabel("Fit Graph")
            Button {
                setZoom(zoom * 1.3)
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Zoom In")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
    }

    private static func shortened(_ title: String, isFocus: Bool) -> String {
        guard !isFocus, title.count > labelCharacterLimit else {
            return title
        }
        return title.prefix(labelCharacterLimit).trimmingCharacters(in: .whitespaces) + "…"
    }

    private func setZoom(_ value: CGFloat) {
        withAnimation(Motion.quick) {
            zoom = min(max(value, 0.3), 6)
            zoomAtGestureStart = zoom
        }
    }

    private func layOut() async {
        let prepared = GraphScene(data: data)
        let nodeCount = prepared.nodes.count
        let links = prepared.links.map { ($0.source, $0.target) }
        let computed = await Task.detached(priority: .userInitiated) {
            GraphLayout.positions(nodeCount: nodeCount, links: links)
        }.value
        guard !Task.isCancelled else {
            return
        }
        scene = prepared
        positions = computed
        hovered = nil
    }

    private func draw(in context: inout GraphicsContext, placement: Placement) {
        guard positions.count == scene.nodes.count, !positions.isEmpty else {
            return
        }
        let focus = hovered
        let focusNeighbors = focus.map { scene.neighbors[$0] } ?? []
        var quietLinks = Path()
        var focusLinks = Path()
        for link in scene.links {
            let touchesFocus = focus == link.source || focus == link.target
            let start = placement.point(for: link.source)
            let end = placement.point(for: link.target)
            if touchesFocus {
                focusLinks.move(to: start)
                focusLinks.addLine(to: end)
            } else {
                quietLinks.move(to: start)
                quietLinks.addLine(to: end)
            }
        }
        context.stroke(
            quietLinks,
            with: .color(Color.primary.opacity(focus == nil ? 0.14 : 0.06)),
            lineWidth: 1
        )
        context.stroke(focusLinks, with: .color(Color.accentColor.opacity(0.75)), lineWidth: 1.5)

        let showsEveryLabel =
            scene.nodes.count <= Self.smallGraphNodeCount
            || placement.effectiveScale >= Self.labelZoomThreshold
        for index in scene.nodes.indices {
            let node = scene.nodes[index]
            let center = placement.point(for: index)
            let radius = scene.radius(of: index)
            let isFocus = focus == index
            let isRelated = isFocus || focusNeighbors.contains(index)
            let opacity: CGFloat = focus == nil || isRelated ? 1 : 0.22
            let circle = Path(
                ellipseIn: CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
            )
            context.fill(circle, with: .color(node.objectType.tint.opacity(opacity)))
            if isFocus {
                context.stroke(circle, with: .color(Color.accentColor), lineWidth: 2)
            }
            if isRelated && focus != nil || focus == nil && showsEveryLabel {
                let label = Text(Self.shortened(node.title, isFocus: isFocus))
                    .font(.system(size: 10.5, weight: isFocus ? .semibold : .regular))
                    .foregroundStyle(isFocus ? Color.primary : Color.secondary)
                context.draw(
                    context.resolve(label),
                    at: CGPoint(x: center.x, y: center.y + radius + 9),
                    anchor: .center
                )
            }
        }
    }
}

nonisolated struct Placement {
    let positions: [CGPoint]
    let origin: CGPoint
    let center: CGPoint
    let effectiveScale: CGFloat

    init(positions: [CGPoint], size: CGSize, zoom: CGFloat, pan: CGSize, padding: CGFloat) {
        self.positions = positions
        let bounds = GraphLayout.bounds(of: positions)
        origin = CGPoint(x: bounds.midX, y: bounds.midY)
        center = CGPoint(x: size.width / 2 + pan.width, y: size.height / 2 + pan.height)
        effectiveScale = GraphLayout.fittingScale(for: bounds, in: size, padding: padding) * zoom
    }

    func point(for index: Int) -> CGPoint {
        CGPoint(
            x: center.x + (positions[index].x - origin.x) * effectiveScale,
            y: center.y + (positions[index].y - origin.y) * effectiveScale
        )
    }

    func node(at location: CGPoint, in scene: GraphScene, slop: CGFloat) -> Int? {
        guard positions.count == scene.nodes.count else {
            return nil
        }
        var closest: (index: Int, distance: CGFloat)?
        for index in positions.indices {
            let point = point(for: index)
            let distance = hypot(point.x - location.x, point.y - location.y)
            if distance <= scene.radius(of: index) + slop, distance < closest?.distance ?? .infinity {
                closest = (index, distance)
            }
        }
        return closest?.index
    }
}

struct GraphLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            ForEach(ObjectType.displayOrder, id: \.self) { type in
                HStack(spacing: 5) {
                    Circle()
                        .fill(type.tint)
                        .frame(width: 7, height: 7)
                    Text(type.pluralTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
