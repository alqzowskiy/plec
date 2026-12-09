import AppKit
import PlecCore

extension BoardCanvasView {
    static let dragThreshold: CGFloat = 3

    func viewPoint(for event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    var pointerWorld: CGPoint? {
        guard let window else { return nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(point) ? viewport.worldPoint(point) : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
            owner: self
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: viewport.worldPoint(viewPoint(for: event)))
    }

    override func mouseExited(with event: NSEvent) {
        guard interaction.isIdle else { return }
        hoverTarget = .empty
        connectorNodeId = nil
        refreshOverlays()
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor(for: hoverTarget).set()
    }

    func refreshOverlays() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncOverlays()
        CATransaction.commit()
    }

    func updateHover(at world: CGPoint) {
        guard interaction.isIdle else { return }
        let target = hitTest(world: world)
        var connector: String?
        switch target {
        case .connector(let id, _), .node(let id), .resize(let id, _), .sectionLabel(let id):
            connector = id
        case .edge, .edgeLabel, .empty:
            if let current = connectorNodeId, let index = scene.indexById[current] {
                let reach = (CanvasHitTesting.connectorOffset + CanvasHitTesting.connectorRadius) / viewport.scale
                if displayFrames[index].insetBy(dx: -reach, dy: -reach).contains(world) {
                    connector = current
                }
            }
        }
        if connector == draftNode?.id {
            connector = nil
        }
        let changed = target != hoverTarget || connector != connectorNodeId
        hoverTarget = target
        connectorNodeId = connector
        if changed {
            refreshOverlays()
        }
        cursor(for: target).set()
    }

    func cursor(for target: CanvasHitTarget) -> NSCursor {
        if case .panning = interaction {
            return .closedHand
        }
        if isSpaceHeld {
            return .openHand
        }
        switch target {
        case .resize(_, let handle):
            return NSCursor.frameResize(position: Self.cursorPosition(for: handle), directions: .all)
        case .connector:
            return .crosshair
        default:
            return .arrow
        }
    }

    static func cursorPosition(for handle: ResizeHandle) -> NSCursor.FrameResizePosition {
        switch (handle.contains(.top), handle.contains(.bottom), handle.contains(.left), handle.contains(.right)) {
        case (true, _, true, _): .topLeft
        case (true, _, _, true): .topRight
        case (_, true, true, _): .bottomLeft
        case (_, true, _, true): .bottomRight
        case (true, _, _, _): .top
        case (_, true, _, _): .bottom
        case (_, _, true, _): .left
        default: .right
        }
    }

    override func mouseDown(with event: NSEvent) {
        if inlineEditor != nil {
            finishEditing(commit: true)
        }
        window?.makeFirstResponder(self)
        flushNudge()
        viewportAnimation = nil
        let point = viewPoint(for: event)
        let world = viewport.worldPoint(point)
        if isSpaceHeld {
            interaction = .panning(last: point)
            NSCursor.closedHand.set()
            return
        }
        let target = hitTest(world: world)
        if event.clickCount >= 2 {
            handleDoubleClick(on: target, at: world)
            return
        }
        let extending = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        switch target {
        case .connector(let id, let side):
            interaction = .connecting(ConnectSession(sourceId: id, side: side, currentWorld: world, targetId: nil))
            refreshOverlays()
        case .resize(let id, let handle):
            selection = CanvasSelection(nodeIds: [id])
            beginResize(nodeId: id, handle: handle, at: world)
        case .node(let id), .sectionLabel(let id):
            let wasSelected = selection.contains(node: id)
            if extending {
                var next = selection
                if wasSelected {
                    next.nodeIds.remove(id)
                } else {
                    next.nodeIds.insert(id)
                }
                selection = next
            } else if !wasSelected {
                selection = CanvasSelection(nodeIds: [id])
            }
            interaction = .pressing(PressSession(nodeId: id, startView: point, startWorld: world, wasSelected: wasSelected, extending: extending))
        case .edge(let id), .edgeLabel(let id):
            if extending {
                var next = selection
                if next.edgeIds.contains(id) {
                    next.edgeIds.remove(id)
                } else {
                    next.edgeIds.insert(id)
                }
                selection = next
            } else {
                selection = CanvasSelection(edgeIds: [id])
            }
        case .empty:
            let base = extending ? selection : .empty
            selection = base
            interaction = .selecting(BandSession(startWorld: world, currentWorld: world, base: base))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = viewPoint(for: event)
        continueInteraction(at: point, snapping: !event.modifierFlags.contains(.option))
    }

    func continueInteraction(at point: CGPoint, snapping: Bool) {
        let world = viewport.worldPoint(point)
        switch interaction {
        case .idle:
            return
        case .pressing(let press):
            guard press.startView.distance(to: point) > Self.dragThreshold,
                  selection.contains(node: press.nodeId)
            else { return }
            beginMove(from: press)
            continueInteraction(at: point, snapping: snapping)
            return
        case .moving(var session):
            let raw = CGVector(dx: world.x - session.startWorld.x, dy: world.y - session.startWorld.y)
            let proposed = session.startBounds.offsetBy(raw)
            let snap = snapping
                ? CanvasSnapping.snapMove(proposed, against: session.candidates, threshold: CanvasSnapping.screenThreshold / viewport.scale, snapsToGrid: true)
                : MoveSnap(offset: .zero, guides: [])
            session.offset = CGVector(dx: raw.dx + snap.offset.dx, dy: raw.dy + snap.offset.dy)
            guides = snap.guides
            for (id, start) in session.startFrames {
                if let index = scene.indexById[id] {
                    displayFrames[index] = start.offsetBy(session.offset)
                }
            }
            interaction = .moving(session)
        case .resizing(var session):
            let delta = CGVector(dx: world.x - session.startWorld.x, dy: world.y - session.startWorld.y)
            let raw = session.handle.resizing(session.startFrame, by: delta, minimumSize: session.minimumSize)
            if snapping {
                let result = CanvasSnapping.snapResize(
                    raw,
                    handle: session.handle,
                    against: session.candidates,
                    threshold: CanvasSnapping.screenThreshold / viewport.scale,
                    snapsToGrid: true,
                    minimumSize: session.minimumSize
                )
                session.frame = result.frame
                guides = result.guides
            } else {
                session.frame = raw
                guides = []
            }
            if let index = scene.indexById[session.nodeId] {
                displayFrames[index] = session.frame
            }
            interaction = .resizing(session)
        case .selecting(var band):
            band.currentWorld = world
            interaction = .selecting(band)
            let touched = CanvasHitTesting.nodesIntersecting(band.rect, nodes: scene.nodes, frames: displayFrames)
                .filter { $0 != draftNode?.id }
            editor.selection = CanvasSelection(nodeIds: band.base.nodeIds.union(touched), edgeIds: band.base.edgeIds)
        case .connecting(var session):
            session.currentWorld = world
            let target = hitTest(world: world)
            let candidate: String?
            switch target {
            case .node(let id), .resize(let id, _), .sectionLabel(let id):
                candidate = id
            default:
                candidate = nil
            }
            session.targetId = candidate == session.sourceId || candidate == draftNode?.id ? nil : candidate
            interaction = .connecting(session)
        case .panning(let last):
            interaction = .panning(last: point)
            setViewport(viewport.panned(byViewDelta: CGVector(dx: point.x - last.x, dy: point.y - last.y)))
            return
        }
        syncLayers()
    }

    override func mouseUp(with event: NSEvent) {
        let current = interaction
        interaction = .idle
        guides = []
        switch current {
        case .idle:
            break
        case .pressing(let press):
            if press.wasSelected, !press.extending, selection.nodeIds.count + selection.edgeIds.count > 1 {
                selection = CanvasSelection(nodeIds: [press.nodeId])
            }
        case .moving(let session):
            finishMove(session)
        case .resizing(let session):
            finishResize(session)
        case .selecting:
            selectionDidChange()
        case .connecting(let session):
            finishConnection(session)
        case .panning:
            break
        }
        syncLayers()
        updateHover(at: viewport.worldPoint(viewPoint(for: event)))
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else {
            super.otherMouseDown(with: event)
            return
        }
        viewportAnimation = nil
        interaction = .panning(last: viewPoint(for: event))
        NSCursor.closedHand.set()
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard case .panning = interaction else {
            super.otherMouseDragged(with: event)
            return
        }
        continueInteraction(at: viewPoint(for: event), snapping: false)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard case .panning = interaction else {
            super.otherMouseUp(with: event)
            return
        }
        interaction = .idle
        cursor(for: hoverTarget).set()
    }

    func cancelInteraction() {
        guard !interaction.isIdle else { return }
        interaction = .idle
        guides = []
        displayFrames = scene.frames
        syncLayers()
    }

    private func beginMove(from press: PressSession) {
        var ids = selection.nodeIds
        let sections = ids.filter { scene.node($0)?.isSection == true }
        if !sections.isEmpty {
            let owners = SectionMembership.owners(of: scene.nodes, frames: displayFrames)
            ids.formUnion(SectionMembership.members(of: sections, owners: owners))
        }
        if let draft = draftNode?.id {
            ids.remove(draft)
        }
        var startFrames: [String: CGRect] = [:]
        for id in ids {
            if let index = scene.indexById[id] {
                startFrames[id] = displayFrames[index]
            }
        }
        guard let first = startFrames.values.first else { return }
        let bounds = startFrames.values.reduce(first) { $0.union($1) }
        interaction = .moving(MoveSession(
            ids: Set(startFrames.keys),
            startFrames: startFrames,
            startBounds: bounds,
            startWorld: press.startWorld,
            candidates: snapCandidates(excluding: Set(startFrames.keys))
        ))
        connectorNodeId = nil
    }

    func snapCandidates(excluding ids: Set<String>) -> [CGRect] {
        let visible = visibleWorldRect
        let reach = visible.insetBy(dx: -visible.width * 0.25, dy: -visible.height * 0.25)
        var result: [CGRect] = []
        for index in scene.nodes.indices where !ids.contains(scene.nodes[index].id) {
            let frame = displayFrames[index]
            if frame.intersects(reach) {
                result.append(frame)
            }
        }
        return result
    }

    private func finishMove(_ session: MoveSession) {
        let offset = CGVector(dx: session.offset.dx.rounded(), dy: session.offset.dy.rounded())
        guard offset != .zero else {
            displayFrames = scene.frames
            return
        }
        let ids = session.ids
        editor.perform(CanvasStrings.Undo.move) { content in
            content.translateNodes(ids, by: offset)
            content.bringToFront(ids)
            content.refreshEdgeSides(touching: ids)
        }
    }

    private func beginResize(nodeId: String, handle: ResizeHandle, at world: CGPoint) {
        guard let index = scene.indexById[nodeId] else { return }
        let node = scene.nodes[index]
        let minimum = node.isSection ? CGSize(width: 160, height: 96) : CGSize(width: 120, height: 48)
        interaction = .resizing(ResizeSession(
            nodeId: nodeId,
            handle: handle,
            startFrame: displayFrames[index],
            startWorld: world,
            candidates: snapCandidates(excluding: [nodeId]),
            minimumSize: minimum,
            frame: displayFrames[index]
        ))
        connectorNodeId = nil
    }

    private func finishResize(_ session: ResizeSession) {
        guard session.frame != session.startFrame else { return }
        let id = session.nodeId
        let frame = session.frame
        if draftNode?.id == id {
            draftNode?.frame = frame
            rebuildScene()
            return
        }
        editor.perform(CanvasStrings.Undo.resize) { content in
            content.setFrames([id: frame])
            content.refreshEdgeSides(touching: [id])
        }
    }

    private func finishConnection(_ session: ConnectSession) {
        guard let targetId = session.targetId,
              let sourceIndex = scene.indexById[session.sourceId],
              let targetIndex = scene.indexById[targetId]
        else { return }
        let sides = EdgeRouting.sidesForNewEdge(from: displayFrames[sourceIndex], side: session.side, to: displayFrames[targetIndex])
        let edge = factory.edge(from: session.sourceId, side: sides.from, to: targetId, side: sides.to)
        editor.perform(CanvasStrings.Undo.addArrow, selecting: CanvasSelection(edgeIds: [edge.id])) { content in
            content.edges.append(edge)
        }
    }

    private func handleDoubleClick(on target: CanvasHitTarget, at world: CGPoint) {
        interaction = .idle
        switch target {
        case .node(let id):
            guard let node = scene.node(id) else { return }
            switch node.kind {
            case .object:
                if let objectId = node.objectId ?? node.card?.id {
                    openObjectHandler(objectId)
                }
            case .text:
                beginEditingNote(id)
            case .section:
                createDraftNote(at: world)
            case .link:
                if let link = node.url.flatMap(URL.init(string:)) {
                    NSWorkspace.shared.open(link)
                }
            case .file:
                break
            }
        case .sectionLabel(let id):
            beginEditingSectionLabel(id)
        case .edge(let id), .edgeLabel(let id):
            beginEditingEdgeLabel(id)
        case .empty:
            createDraftNote(at: world)
        case .resize, .connector:
            break
        }
    }

    override func scrollWheel(with event: NSEvent) {
        viewportAnimation = nil
        let point = viewPoint(for: event)
        if event.modifierFlags.contains(.command) {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
            guard delta != 0 else { return }
            setViewport(viewport.zoomed(to: viewport.scale * exp(delta), anchoredAt: point))
        } else {
            let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            setViewport(viewport.panned(byViewDelta: CGVector(dx: event.scrollingDeltaX * multiplier, dy: event.scrollingDeltaY * multiplier)))
        }
        followPointerAfterViewportChange(at: point)
    }

    override func magnify(with event: NSEvent) {
        viewportAnimation = nil
        let point = viewPoint(for: event)
        setViewport(viewport.zoomed(to: viewport.scale * (1 + event.magnification), anchoredAt: point))
        followPointerAfterViewportChange(at: point)
    }

    override func smartMagnify(with event: NSEvent) {
        let point = viewPoint(for: event)
        if abs(viewport.scale - 1) < 0.01 {
            zoomToFit()
        } else {
            setViewport(viewport.zoomed(to: 1, anchoredAt: point), animated: true)
        }
    }

    private func followPointerAfterViewportChange(at point: CGPoint) {
        switch interaction {
        case .moving, .resizing, .selecting, .connecting:
            continueInteraction(at: point, snapping: !NSEvent.modifierFlags.contains(.option))
        case .idle:
            updateHover(at: viewport.worldPoint(point))
        case .pressing, .panning:
            break
        }
    }

    static func handleMenuShortcut(_ event: NSEvent?, in window: NSWindow?) -> Bool {
        guard let event, let canvas = window?.firstResponder as? BoardCanvasView else {
            return false
        }
        return canvas.performCanvasShortcut(event)
    }

    func performCanvasShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            return false
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command else {
            return false
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            deleteSelection()
            return true
        }
        if event.charactersIgnoringModifiers == "0" {
            resetZoom()
            return true
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, performCanvasShortcut(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags.contains(.command) {
            if performCanvasShortcut(event) {
                return
            }
            switch characters {
            case "a": selectEverything()
            case "z":
                flushNudge()
                if flags.contains(.shift) {
                    undoManager?.redo()
                } else {
                    undoManager?.undo()
                }
            case "c": copy(nil)
            case "x": cut(nil)
            case "v": paste(nil)
            case "d": duplicate(nil)
            case "=", "+": zoomIn()
            case "-": zoomOut()
            case "0": resetZoom()
            default: super.keyDown(with: event)
            }
            return
        }
        switch event.keyCode {
        case 51, 117:
            deleteSelection()
        case 53:
            if !interaction.isIdle {
                cancelInteraction()
            } else {
                selection = .empty
            }
        case 36, 76:
            activateSelection()
        case 123:
            nudge(by: CGVector(dx: flags.contains(.shift) ? -10 : -1, dy: 0))
        case 124:
            nudge(by: CGVector(dx: flags.contains(.shift) ? 10 : 1, dy: 0))
        case 125:
            nudge(by: CGVector(dx: 0, dy: flags.contains(.shift) ? 10 : 1))
        case 126:
            nudge(by: CGVector(dx: 0, dy: flags.contains(.shift) ? -10 : -1))
        case 49:
            if !event.isARepeat {
                isSpaceHeld = true
                cursor(for: hoverTarget).set()
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49 else {
            super.keyUp(with: event)
            return
        }
        isSpaceHeld = false
        cursor(for: hoverTarget).set()
    }

    override func resignFirstResponder() -> Bool {
        isSpaceHeld = false
        flushNudge()
        return super.resignFirstResponder()
    }

    private func activateSelection() {
        if selection.nodeIds.count == 1, selection.edgeIds.isEmpty, let id = selection.nodeIds.first, let node = scene.node(id) {
            switch node.kind {
            case .text: beginEditingNote(id)
            case .section: beginEditingSectionLabel(id)
            case .object:
                if let objectId = node.objectId ?? node.card?.id {
                    openObjectHandler(objectId)
                }
            case .link, .file: break
            }
        } else if selection.edgeIds.count == 1, selection.nodeIds.isEmpty, let id = selection.edgeIds.first {
            beginEditingEdgeLabel(id)
        }
    }

    func expandedWithSectionMembers(_ ids: Set<String>) -> Set<String> {
        let sections = ids.filter { scene.node($0)?.isSection == true }
        guard !sections.isEmpty else { return ids }
        let owners = SectionMembership.owners(of: scene.nodes, frames: scene.frames)
        return ids.union(SectionMembership.members(of: sections, owners: owners))
    }

    func nudge(by delta: CGVector) {
        let ids = expandedWithSectionMembers(selection.nodeIds)
        guard !ids.isEmpty else { return }
        if ids != nudgeIds {
            flushNudge()
            nudgeIds = ids
        }
        nudgeOffset = CGVector(dx: nudgeOffset.dx + delta.dx, dy: nudgeOffset.dy + delta.dy)
        for id in nudgeIds {
            if let index = scene.indexById[id] {
                displayFrames[index] = scene.frames[index].offsetBy(nudgeOffset)
            }
        }
        syncLayers()
        nudgeTask?.cancel()
        nudgeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.flushNudge()
        }
    }

    func flushNudge() {
        nudgeTask?.cancel()
        nudgeTask = nil
        guard !nudgeIds.isEmpty else { return }
        let ids = nudgeIds
        let offset = nudgeOffset
        nudgeIds = []
        nudgeOffset = .zero
        let changed = editor.perform(CanvasStrings.Undo.nudge) { content in
            content.translateNodes(ids, by: offset)
            content.refreshEdgeSides(touching: ids)
        }
        if !changed {
            rebuildScene()
        }
    }
}
