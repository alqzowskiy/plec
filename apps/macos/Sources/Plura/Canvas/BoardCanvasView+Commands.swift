import AppKit
import PluraCore

extension BoardCanvasView: NSMenuItemValidation {
    static let zoomLevels: [CGFloat] = [0.1, 0.15, 0.25, 0.33, 0.5, 0.67, 0.8, 1, 1.25, 1.5, 2, 3, 4]

    var viewCenter: CGPoint {
        CGPoint(x: bounds.midX, y: bounds.midY)
    }

    var insertionPoint: CGPoint {
        pointerWorld ?? visibleWorldRect.center
    }

    func zoomIn() {
        let next = Self.zoomLevels.first { $0 > viewport.scale * 1.01 } ?? CanvasViewport.maximumScale
        setViewport(viewport.zoomed(to: next, anchoredAt: viewCenter), animated: true)
    }

    func zoomOut() {
        let next = Self.zoomLevels.last { $0 < viewport.scale * 0.99 } ?? CanvasViewport.minimumScale
        setViewport(viewport.zoomed(to: next, anchoredAt: viewCenter), animated: true)
    }

    func resetZoom() {
        setViewport(viewport.zoomed(to: 1, anchoredAt: viewCenter), animated: true)
    }

    func zoomToFit() {
        guard let content = editor.content.contentBounds, bounds.width > 1 else {
            resetZoom()
            return
        }
        setViewport(CanvasViewport.fitting(content, in: bounds.size, padding: 80, maximumScale: 1), animated: true)
    }

    func addNoteFromControls() {
        createDraftNote(at: visibleWorldRect.center)
    }

    func addSectionFromControls() {
        if !selection.nodeIds.isEmpty {
            groupSelectionInSection()
        } else {
            createDraftSection(frame: factory.frame(of: factory.sectionSize, centeredAt: visibleWorldRect.center))
        }
    }

    func groupSelectionInSection() {
        let frames = selection.nodeIds.compactMap { id in scene.indexById[id].map { displayFrames[$0] } }
        guard let frame = factory.sectionFrame(enclosing: frames) else { return }
        createDraftSection(frame: frame)
    }

    func reveal(nodeId: String) {
        guard let index = scene.indexById[nodeId] else { return }
        selection = CanvasSelection(nodeIds: [nodeId])
        setViewport(viewport.revealing(displayFrames[index], in: bounds.size), animated: true)
        if let handle = cardHandles[nodeId], !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            CanvasLayers.pulse(handle.container)
        }
    }

    func deleteSelection() {
        flushNudge()
        let current = selection
        guard !current.isEmpty else { return }
        editor.perform(CanvasStrings.Undo.delete, selecting: .empty) { content in
            content.remove(current)
        }
    }

    func selectEverything() {
        selection = CanvasSelection(nodeIds: editor.content.nodeIds)
    }

    override func selectAll(_ sender: Any?) {
        selectEverything()
    }

    @objc func delete(_ sender: Any?) {
        deleteSelection()
    }

    @objc func copy(_ sender: Any?) {
        guard !selection.nodeIds.isEmpty else { return }
        BoardFragment(content: editor.content, selection: selection).write(to: .general)
    }

    @objc func cut(_ sender: Any?) {
        guard !selection.nodeIds.isEmpty else { return }
        copy(sender)
        let current = selection
        editor.perform(CanvasStrings.Undo.cut, selecting: .empty) { content in
            content.remove(current)
        }
    }

    @objc func paste(_ sender: Any?) {
        flushNudge()
        let pasteboard = NSPasteboard.general
        if let fragment = BoardFragment.read(from: pasteboard), !fragment.isEmpty {
            insert(fragment, centeredAt: insertionPoint, actionName: CanvasStrings.Undo.paste)
        } else if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let note = factory.note(centeredAt: insertionPoint, text: text)
            editor.perform(CanvasStrings.Undo.paste, selecting: CanvasSelection(nodeIds: [note.id])) { content in
                content.nodes.append(note)
            }
        }
    }

    @objc func duplicate(_ sender: Any?) {
        guard !selection.nodeIds.isEmpty else { return }
        let fragment = BoardFragment(content: editor.content, selection: selection)
        guard let bounds = fragment.bounds else { return }
        let step = CanvasSnapping.gridSize * 3
        insert(fragment, centeredAt: CGPoint(x: bounds.midX + step, y: bounds.midY + step), actionName: CanvasStrings.Undo.duplicate)
    }

    private func insert(_ fragment: BoardFragment, centeredAt center: CGPoint, actionName: String) {
        guard let bounds = fragment.bounds else { return }
        let origin = CanvasSnapping.gridPoint(CGPoint(x: center.x - bounds.width / 2, y: center.y - bounds.height / 2))
        let offset = CGVector(dx: origin.x - bounds.minX, dy: origin.y - bounds.minY)
        let pasted = fragment.instantiated(offset: offset, makeId: factory.makeId)
        editor.perform(actionName, selecting: CanvasSelection(nodeIds: pasted.nodeIds)) { content in
            for node in pasted.nodes.reversed() where node.isSection {
                content.insertSection(node)
            }
            content.nodes.append(contentsOf: pasted.nodes.filter { !$0.isSection })
            content.edges.append(contentsOf: pasted.edges)
        }
    }

    func setColor(_ color: String?) {
        let current = selection
        guard !current.isEmpty else { return }
        editor.perform(CanvasStrings.Undo.changeColor) { content in
            content.setColor(color, nodes: current.nodeIds, edges: current.edgeIds)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(duplicate(_:)):
            return !selection.nodeIds.isEmpty && inlineEditor == nil
        case #selector(delete(_:)):
            return !selection.isEmpty && inlineEditor == nil
        case #selector(selectAll(_:)):
            return !editor.content.nodes.isEmpty
        case #selector(paste(_:)):
            let pasteboard = NSPasteboard.general
            return pasteboard.data(forType: BoardFragment.pasteboardType) != nil || pasteboard.string(forType: .string) != nil
        default:
            return true
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if inlineEditor != nil {
            finishEditing(commit: true)
        }
        flushNudge()
        let world = viewport.worldPoint(viewPoint(for: event))
        contextMenuWorld = world
        let target = hitTest(world: world)
        if let nodeId = target.nodeId {
            if !selection.contains(node: nodeId) {
                selection = CanvasSelection(nodeIds: [nodeId])
            }
        } else if let edgeId = target.edgeId {
            if !selection.contains(edge: edgeId) {
                selection = CanvasSelection(edgeIds: [edgeId])
            }
        } else {
            selection = .empty
        }
        return selection.isEmpty ? canvasMenu() : selectionMenu()
    }

    private func item(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        item.target = self
        return item
    }

    private func canvasMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item(CanvasStrings.Menu.addNote, #selector(menuAddNote(_:))))
        menu.addItem(item(CanvasStrings.Menu.addSection, #selector(menuAddSection(_:))))
        menu.addItem(.separator())
        menu.addItem(item(CanvasStrings.Menu.paste, #selector(paste(_:)), key: "v"))
        menu.addItem(item(CanvasStrings.Menu.selectAll, #selector(selectAll(_:)), key: "a"))
        menu.addItem(.separator())
        menu.addItem(item(CanvasStrings.Menu.zoomToFit, #selector(menuZoomToFit(_:))))
        menu.addItem(item(CanvasStrings.Menu.actualSize, #selector(menuActualSize(_:)), key: "0"))
        return menu
    }

    private func selectionMenu() -> NSMenu {
        let menu = NSMenu()
        let nodes = selection.nodeIds.compactMap { scene.node($0) }
        let single = selection.count == 1 ? nodes.first : nil
        if let single {
            switch single.kind {
            case .object:
                menu.addItem(item(CanvasStrings.Menu.open, #selector(menuOpen(_:))))
            case .text:
                menu.addItem(item(CanvasStrings.Menu.editText, #selector(menuEdit(_:))))
            case .section:
                menu.addItem(item(CanvasStrings.Menu.renameSection, #selector(menuEdit(_:))))
            case .link, .file:
                break
            }
        }
        if nodes.isEmpty, selection.edgeIds.count == 1 {
            menu.addItem(item(CanvasStrings.Menu.editLabel, #selector(menuEdit(_:))))
            menu.addItem(item(CanvasStrings.Menu.reverseDirection, #selector(menuReverse(_:))))
        }
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        if nodes.contains(where: { !$0.isSection }) {
            menu.addItem(item(CanvasStrings.Menu.groupInSection, #selector(menuGroup(_:))))
        }
        menu.addItem(colorMenuItem())
        menu.addItem(.separator())
        if !nodes.isEmpty {
            menu.addItem(item(CanvasStrings.Menu.cut, #selector(cut(_:)), key: "x"))
            menu.addItem(item(CanvasStrings.Menu.copy, #selector(copy(_:)), key: "c"))
            menu.addItem(item(CanvasStrings.Menu.duplicate, #selector(duplicate(_:)), key: "d"))
            menu.addItem(.separator())
        }
        let deleteItem = item(CanvasStrings.Menu.delete, #selector(delete(_:)), key: "\u{8}", modifiers: [])
        menu.addItem(deleteItem)
        return menu
    }

    private func colorMenuItem() -> NSMenuItem {
        let parent = NSMenuItem(title: CanvasStrings.Menu.color, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let colors = Set(selection.nodeIds.compactMap { scene.node($0)?.color } + selection.edgeIds.compactMap { id in
            scene.edgeIndexById[id].flatMap { scene.edges[$0].color }
        })
        let hasUncolored = selection.nodeIds.contains { scene.node($0)?.color == nil }
            || selection.edgeIds.contains { id in scene.edgeIndexById[id].map { scene.edges[$0].color == nil } ?? false }
        let none = item(CanvasStrings.Menu.noColor, #selector(menuColor(_:)))
        none.representedObject = nil
        none.state = colors.isEmpty ? .on : (hasUncolored ? .mixed : .off)
        submenu.addItem(none)
        submenu.addItem(.separator())
        for choice in CanvasColorChoice.allCases {
            let entry = item(choice.title, #selector(menuColor(_:)))
            entry.representedObject = choice.rawValue
            entry.image = Self.swatch(palette.presetTint(choice))
            entry.state = colors.contains(choice.rawValue) ? (colors.count == 1 && !hasUncolored ? .on : .mixed) : .off
            submenu.addItem(entry)
        }
        parent.submenu = submenu
        return parent
    }

    static func swatch(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        return image
    }

    @objc private func menuAddNote(_ sender: Any?) {
        createDraftNote(at: contextMenuWorld ?? visibleWorldRect.center)
    }

    @objc private func menuAddSection(_ sender: Any?) {
        let center = contextMenuWorld ?? visibleWorldRect.center
        createDraftSection(frame: factory.frame(of: factory.sectionSize, centeredAt: center))
    }

    @objc private func menuZoomToFit(_ sender: Any?) {
        zoomToFit()
    }

    @objc private func menuActualSize(_ sender: Any?) {
        resetZoom()
    }

    @objc private func menuOpen(_ sender: Any?) {
        guard let id = selection.nodeIds.first, let node = scene.node(id), let objectId = node.objectId ?? node.card?.id else { return }
        openObjectHandler(objectId)
    }

    @objc private func menuEdit(_ sender: Any?) {
        if let id = selection.nodeIds.first, let node = scene.node(id) {
            if node.isSection {
                beginEditingSectionLabel(id)
            } else {
                beginEditingNote(id)
            }
        } else if let id = selection.edgeIds.first {
            beginEditingEdgeLabel(id)
        }
    }

    @objc private func menuReverse(_ sender: Any?) {
        guard let id = selection.edgeIds.first else { return }
        editor.perform(CanvasStrings.Undo.reverseArrow) { content in
            content.reverseEdge(id)
        }
    }

    @objc private func menuGroup(_ sender: Any?) {
        groupSelectionInSection()
    }

    @objc private func menuColor(_ sender: NSMenuItem) {
        setColor(sender.representedObject as? String)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        ObjectDropReading.offersObjects(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        ObjectDropReading.offersObjects(sender.draggingPasteboard) ? .copy : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let payloads = ObjectDropReading.payloads(from: sender.draggingPasteboard)
        guard !payloads.isEmpty else { return false }
        let world = viewport.worldPoint(convert(sender.draggingLocation, from: nil))
        dropObjects(payloads, at: world)
        return true
    }

    func dropObjects(_ payloads: [ObjectDragPayload], at world: CGPoint) {
        finishEditing(commit: true)
        flushNudge()
        var seen: Set<String> = []
        var existing: [String] = []
        var fresh: [ObjectDragPayload] = []
        for payload in payloads where seen.insert(payload.id).inserted {
            if let node = editor.content.existingObjectNode(objectId: payload.id, path: payload.path) {
                existing.append(node.id)
            } else {
                fresh.append(payload)
            }
        }
        guard !fresh.isEmpty else {
            if existing.count == 1, let id = existing.first {
                reveal(nodeId: id)
            } else if !existing.isEmpty {
                selection = CanvasSelection(nodeIds: Set(existing))
                if let bounds = editor.content.bounds(of: Set(existing)) {
                    setViewport(viewport.revealing(bounds, in: self.bounds.size), animated: true)
                }
            }
            return
        }
        let positions = factory.dropPositions(count: fresh.count, around: world)
        let nodes = zip(fresh, positions).map { payload, position in
            factory.objectCard(for: payload, centeredAt: position)
        }
        let ids = Set(nodes.map(\.id)).union(existing)
        editor.perform(CanvasStrings.Undo.addObject, selecting: CanvasSelection(nodeIds: ids)) { content in
            content.nodes.append(contentsOf: nodes)
        }
        window?.makeFirstResponder(self)
    }
}
