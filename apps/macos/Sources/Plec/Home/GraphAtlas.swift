import PlecCore
import SwiftUI

final class AtlasCamera {
    var zoom: CGFloat = 1
    var pan: CGSize = .zero
    private var lastTick: Date?

    func step(towardZoom targetZoom: CGFloat, pan targetPan: CGSize, at date: Date, snaps: Bool) {
        let elapsed = lastTick.map { min(max(date.timeIntervalSince($0), 0), 0.1) } ?? 0.1
        lastTick = date
        let progress = snaps ? 1 : 1 - exp(-elapsed * 4.2)
        zoom += (targetZoom - zoom) * progress
        pan.width += (targetPan.width - pan.width) * progress
        pan.height += (targetPan.height - pan.height) * progress
    }
}

struct GraphAtlas: View {
    let isExploring: Bool
    let focusID: String?
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let onOpen: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var data: GraphData?
    @State private var scene = GraphScene(data: GraphData(nodes: [], edges: [], totalNodes: 0))
    @State private var positions: [CGPoint] = []
    @State private var camera = AtlasCamera()
    @State private var userZoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat = 1
    @State private var userPan: CGSize = .zero
    @State private var panAtGestureStart: CGSize = .zero
    @State private var hovered: Int?
    @State private var hiddenTypes: Set<ObjectType> = []

    private static let nodeLimit: UInt32 = 400
    private static let padding: CGFloat = 56
    private static let hitSlop: CGFloat = 7
    private static let focusZoom: CGFloat = 2.1
    private static let restingZoom: CGFloat = 1.3
    private static let labelZoomThreshold: CGFloat = 1.25
    private static let smallGraphNodeCount = 36
    private static let labelCharacterLimit = 26

    private struct ReloadKey: Hashable {
        let vault: String
        let objects: Int
    }

    private var isPaused: Bool {
        AppEnvironment.isRunningTests || activeState == .inactive
    }

    private var showsAgentPulses: Bool {
        !AppEnvironment.isRunningTests && !model.agentActivity.pulses.isEmpty
    }

    private var isEmpty: Bool {
        data != nil && scene.nodes.isEmpty
    }

    private var catalog: TypeCatalog {
        model.typeCatalog
    }

    private var emptySecondaryType: ObjectType? {
        let creatable = catalog.creatableTypes
        if catalog.hasPapers {
            return creatable.contains(.concept) ? .concept : creatable.first { $0 != .paper }
        }
        return creatable.dropFirst().first
    }

    private var emptyActionTitle: String {
        if catalog.hasPapers {
            return String(localized: "Import Paper…")
        }
        return catalog.creatableTypes.first.map { catalog.newItemTitle(of: $0) } ?? String(localized: "New…")
    }

    private func emptyAction() {
        if catalog.hasPapers {
            model.isArxivImportPresented = true
        } else if let first = catalog.creatableTypes.first {
            Task {
                await model.createObject(of: first)
            }
        } else {
            model.isNewItemChooserPresented = true
        }
    }

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: 1 / 30, paused: isPaused && !showsAgentPulses)) { timeline in
                let placement = advance(to: timeline.date, in: proxy.size)
                let time = reducesMotion || isPaused ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let pulse = model.sync.pulse
                let agentPulses = model.agentActivity.pulses
                let viewers = model.sync.viewersByObject
                Canvas { context, _ in
                    draw(
                        in: &context,
                        placement: placement,
                        time: time,
                        pulse: pulse,
                        agentPulses: agentPulses,
                        viewers: viewers,
                        date: timeline.date
                    )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { value in
                            userPan = CGSize(
                                width: panAtGestureStart.width + value.translation.width,
                                height: panAtGestureStart.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            panAtGestureStart = userPan
                        }
                )
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            userZoom = min(max(zoomAtGestureStart * value.magnification, 0.3), 6)
                        }
                        .onEnded { _ in
                            zoomAtGestureStart = userZoom
                        }
                )
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            if let index = visibleNode(at: value.location, placement: placement) {
                                onOpen(scene.nodes[index].id)
                            }
                        }
                )
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        hovered = visibleNode(at: location, placement: placement)
                    case .ended:
                        hovered = nil
                    }
                }
                .allowsHitTesting(isExploring)
            }
            .overlay(alignment: .bottomLeading) {
                if isExploring, !scene.nodes.isEmpty {
                    GraphLegend(hiddenTypes: $hiddenTypes)
                        .padding(.leading, leadingInset + 14)
                        .padding(.bottom, 22)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isExploring, !scene.nodes.isEmpty {
                    controls
                        .padding(.trailing, trailingInset + 14)
                        .padding(.bottom, 22)
                        .transition(.opacity)
                }
            }
            .overlay {
                if isExploring, isEmpty {
                    EmptyStateView(
                        symbol: "point.3.connected.trianglepath.dotted",
                        title: String(localized: "Nothing to connect yet"),
                        message: String(localized: "Add a few objects and link them with [[double brackets]]. Their connections will show up here."),
                        actionTitle: emptyActionTitle,
                        action: emptyAction,
                        secondaryTitle: emptySecondaryType.map { model.typeCatalog.newItemTitle(of: $0) },
                        secondaryAction: emptySecondaryType.map { type in
                            {
                                Task {
                                    await model.createObject(of: type)
                                }
                            }
                        }
                    )
                    .padding(.leading, leadingInset)
                    .padding(.trailing, trailingInset)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            Text("Graph of \(scene.nodes.count) objects and \(scene.links.count) links")
        )
        .task(id: ReloadKey(vault: model.vaultPath, objects: model.objectsVersion)) {
            await load()
        }
        .onChange(of: isExploring) {
            hovered = nil
        }
    }

    private var controls: some View {
        HStack(spacing: 2) {
            Button {
                setZoom(userZoom / 1.3)
            } label: {
                Image(systemName: "minus")
            }
            .accessibilityLabel("Zoom Out")
            Button {
                userZoom = 1
                zoomAtGestureStart = 1
                userPan = .zero
                panAtGestureStart = .zero
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityLabel("Fit Graph")
            Button {
                setZoom(userZoom * 1.3)
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Zoom In")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .glassSurface(in: Capsule())
    }

    private func setZoom(_ value: CGFloat) {
        userZoom = min(max(value, 0.3), 6)
        zoomAtGestureStart = userZoom
    }

    private func advance(to date: Date, in size: CGSize) -> Placement {
        let resting = Placement(
            positions: positions,
            size: size,
            zoom: 1,
            pan: .zero,
            padding: Self.padding
        )
        var targetZoom = Self.restingZoom
        var targetPan = CGSize(width: (leadingInset - trailingInset) / 2, height: 0)
        if isExploring {
            targetZoom = userZoom
            targetPan = CGSize(
                width: userPan.width + (leadingInset - trailingInset) / 2,
                height: userPan.height
            )
        } else if let focusID, let index = scene.nodes.firstIndex(where: { $0.id == focusID }),
            positions.indices.contains(index)
        {
            targetZoom = Self.focusZoom
            let scale = resting.effectiveScale * targetZoom
            let desired = CGPoint(
                x: leadingInset + (size.width - leadingInset) * 0.5,
                y: size.height * 0.5
            )
            targetPan = CGSize(
                width: desired.x - size.width / 2 - (positions[index].x - resting.origin.x) * scale,
                height: desired.y - size.height / 2 - (positions[index].y - resting.origin.y) * scale
            )
        }
        camera.step(
            towardZoom: targetZoom,
            pan: targetPan,
            at: date,
            snaps: reducesMotion || isPaused
        )
        return Placement(
            positions: positions,
            size: size,
            zoom: camera.zoom,
            pan: camera.pan,
            padding: Self.padding
        )
    }

    private func load() async {
        guard let client = model.client else {
            return
        }
        let limit = Self.nodeLimit
        let loaded = try? await client.perform { try $0.graph(nodeLimit: limit) }
        guard let loaded, !Task.isCancelled, loaded != data else {
            return
        }
        let prepared = GraphScene(data: loaded)
        let nodeCount = prepared.nodes.count
        let links = prepared.links.map { ($0.source, $0.target) }
        let computed = await Task.detached(priority: .userInitiated) {
            GraphLayout.positions(nodeCount: nodeCount, links: links)
        }.value
        guard !Task.isCancelled else {
            return
        }
        data = loaded
        scene = prepared
        positions = computed
        hovered = nil
    }

    private func visibleNode(at location: CGPoint, placement: Placement) -> Int? {
        guard isExploring,
            let index = placement.node(at: location, in: scene, slop: Self.hitSlop),
            !hiddenTypes.contains(scene.nodes[index].objectType)
        else {
            return nil
        }
        return index
    }

    private func drift(of index: Int, at time: TimeInterval) -> CGSize {
        guard time != 0 else {
            return .zero
        }
        let seed = Double(index)
        return CGSize(
            width: sin(time * 0.31 + seed * 1.7) * 3.2,
            height: cos(time * 0.27 + seed * 2.3) * 3.2
        )
    }

    private func drawViewers(
        _ viewers: [ObjectViewer],
        around center: CGPoint,
        radius: CGFloat,
        in context: inout GraphicsContext
    ) {
        guard let first = viewers.first else {
            return
        }
        let ringRadius = radius + 4
        let ring = Path(
            ellipseIn: CGRect(
                x: center.x - ringRadius,
                y: center.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
        )
        context.stroke(
            ring,
            with: .color(MemberColor.color(hex: first.colorHex, userID: first.id)),
            lineWidth: first.isEditing ? 2 : 1.5
        )
        let dotRadius: CGFloat = 4
        for (offset, viewer) in viewers.prefix(ViewerAvatars.shown).enumerated() {
            let angle = -CGFloat.pi / 4 + CGFloat(offset) * 0.6
            let dot = CGPoint(x: center.x + cos(angle) * ringRadius, y: center.y + sin(angle) * ringRadius)
            let disc = Path(
                ellipseIn: CGRect(x: dot.x - dotRadius, y: dot.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
            )
            context.fill(disc, with: .color(MemberColor.color(hex: viewer.colorHex, userID: viewer.id)))
        }
    }

    private func draw(
        in context: inout GraphicsContext,
        placement: Placement,
        time: TimeInterval,
        pulse: GraphPulse?,
        agentPulses: AgentPulses,
        viewers: [String: [ObjectViewer]],
        date: Date
    ) {
        guard positions.count == scene.nodes.count, !positions.isEmpty else {
            return
        }
        let focus = isExploring ? hovered : scene.nodes.firstIndex { $0.id == focusID }
        let focusNeighbors = focus.map { scene.neighbors[$0] } ?? []
        let isHidden = scene.nodes.map { isExploring && hiddenTypes.contains($0.objectType) }
        let points = scene.nodes.indices.map { index in
            let point = placement.point(for: index)
            let shift = drift(of: index, at: time)
            return CGPoint(x: point.x + shift.width, y: point.y + shift.height)
        }

        var quietLinks = Path()
        var focusLinks = Path()
        for link in scene.links where !isHidden[link.source] && !isHidden[link.target] {
            if focus == link.source || focus == link.target {
                focusLinks.move(to: points[link.source])
                focusLinks.addLine(to: points[link.target])
            } else {
                quietLinks.move(to: points[link.source])
                quietLinks.addLine(to: points[link.target])
            }
        }
        context.stroke(
            quietLinks,
            with: .color(Palette.textTertiary.opacity(focus == nil ? 0.4 : 0.2)),
            lineWidth: 1
        )
        context.stroke(focusLinks, with: .color(Color.accentColor.opacity(0.85)), lineWidth: 1.5)

        for index in scene.nodes.indices where !isHidden[index] {
            let tint = catalog.tint(of: scene.nodes[index].objectType)
            let center = points[index]
            let radius = scene.radius(of: index) * (isExploring ? 1 : 1.25)
            let isFocus = focus == index
            let isRelated = isFocus || focusNeighbors.contains(index)
            let presence: CGFloat = focus == nil || isRelated ? 1 : 0.35
            let glowRadius = radius * (isFocus ? 9 : 5) + (isFocus ? 46 : 16)
            let glow = Path(
                ellipseIn: CGRect(
                    x: center.x - glowRadius,
                    y: center.y - glowRadius,
                    width: glowRadius * 2,
                    height: glowRadius * 2
                )
            )
            context.fill(
                glow,
                with: .radialGradient(
                    Gradient(colors: [
                        tint.opacity((isFocus ? 0.5 : 0.22) * presence),
                        tint.opacity(0),
                    ]),
                    center: center,
                    startRadius: 0,
                    endRadius: glowRadius
                )
            )
            let circle = Path(
                ellipseIn: CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
            )
            context.fill(circle, with: .color(tint.opacity(presence)))
            if let present = viewers[scene.nodes[index].id], !present.isEmpty {
                drawViewers(present, around: center, radius: radius, in: &context)
            }
            if let pulse, pulse.ids.contains(scene.nodes[index].id),
                let progress = pulse.progress(at: date, reduceMotion: reducesMotion)
            {
                let ringRadius = radius + 3 + CGFloat(progress) * 18
                let ring = Path(
                    ellipseIn: CGRect(
                        x: center.x - ringRadius,
                        y: center.y - ringRadius,
                        width: ringRadius * 2,
                        height: ringRadius * 2
                    )
                )
                context.stroke(ring, with: .color(tint.opacity((1 - progress) * 0.85)), lineWidth: 1.5)
            }
            if let ring = agentPulses.ring(for: scene.nodes[index].id, at: date, reduceMotion: reducesMotion) {
                ring.stroke(around: center, radius: radius, tint: tint, in: &context)
            }
        }

        guard isExploring else {
            return
        }
        let showsEveryLabel =
            scene.nodes.count <= Self.smallGraphNodeCount
            || placement.effectiveScale >= Self.labelZoomThreshold
        let order = scene.nodes.indices
            .filter { !isHidden[$0] }
            .sorted { first, second in
                let firstRank = first == focus ? 2 : focusNeighbors.contains(first) ? 1 : 0
                let secondRank = second == focus ? 2 : focusNeighbors.contains(second) ? 1 : 0
                if firstRank != secondRank {
                    return firstRank > secondRank
                }
                return scene.nodes[first].degree > scene.nodes[second].degree
            }
        var occupied: [CGRect] = []
        for index in order {
            let isFocus = focus == index
            let isRelated = isFocus || focusNeighbors.contains(index)
            guard isRelated && focus != nil || focus == nil && showsEveryLabel else {
                continue
            }
            let title = scene.nodes[index].title
            let shown = isFocus || title.count <= Self.labelCharacterLimit
                ? title
                : title.prefix(Self.labelCharacterLimit).trimmingCharacters(in: .whitespaces) + "…"
            let label = context.resolve(
                Text(shown)
                    .font(.system(size: 11, weight: isFocus ? .semibold : .regular))
                    .foregroundStyle(isFocus ? Palette.textPrimary : Palette.textSecondary)
            )
            let size = label.measure(in: CGSize(width: 280, height: 40))
            let anchor = CGPoint(x: points[index].x, y: points[index].y + scene.radius(of: index) + 10)
            let frame = CGRect(
                x: anchor.x - size.width / 2 - 3,
                y: anchor.y - size.height / 2 - 1,
                width: size.width + 6,
                height: size.height + 2
            )
            if !isFocus, occupied.contains(where: { $0.intersects(frame) }) {
                continue
            }
            occupied.append(frame)
            context.draw(label, at: anchor, anchor: .center)
        }
    }
}
