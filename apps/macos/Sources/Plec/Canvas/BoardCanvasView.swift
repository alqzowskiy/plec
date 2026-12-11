import AppKit
import PlecCore
import QuartzCore

final class BoardCanvasView: NSView {
    static let synchronousRenderBudget: CFTimeInterval = 0.003
    static let queuedRenderBudget: CFTimeInterval = 0.004
    static let zoomSettleDelay: CFTimeInterval = 0.14
    static let cullingMargin: CGFloat = 0.25

    var commitHandler: ([BoardNode], [BoardEdge]) -> Void = { _, _ in }
    var openObjectHandler: (String) -> Void = { _ in }
    weak var controller: BoardCanvasController? {
        didSet { publishState() }
    }

    let factory: BoardNodeFactory
    private(set) lazy var editor: BoardEditor = BoardEditor(
        undoManagerProvider: { [weak self] in self?.undoManager },
        commitHandler: { [weak self] nodes, edges in self?.commitHandler(nodes, edges) }
    )

    var viewport = CanvasViewport()
    var documentPath: String?
    var lastRevision: String?
    var needsInitialPlacement = true

    let layerHost = CanvasLayerHostView()
    let dotGrid = CanvasDotGrid()
    let worldLayer = CanvasLayers.plain()
    let sectionsLayer = CanvasLayers.plain()
    let edgesLayer = CanvasLayers.plain()
    let cardsLayer = CanvasLayers.plain()
    let worldOverlayLayer = CanvasLayers.plain()
    let screenOverlayLayer = CanvasLayers.plain()
    let guidesLayer = CanvasLayers.shape()
    let rubberBandLayer = CanvasLayers.shape()
    let connectorHandles = ConnectorHandlesLayer()
    let connectionPreview = EdgeLayerHandle()

    var scene = CanvasScene()
    var displayFrames: [CGRect] = []
    var edgeCurves: [EdgeCurve?] = []
    var edgeKeys: [EdgeGeometryKey?] = []
    var edgeLabelFrames: [CGRect?] = []
    var edgeExtents: [CGRect] = []
    var cardHandles: [String: CardLayerHandle] = [:]
    var cardPool: [CardLayerHandle] = []
    var sectionHandles: [String: SectionLayerHandle] = [:]
    var edgeHandles: [String: EdgeLayerHandle] = [:]
    var labelSizes: [LabelImageKey: CGSize] = [:]

    var palette: CanvasPalette
    let cardImages = CanvasImageCache(budget: 192 << 20)
    let labelImages = CanvasImageCache(budget: 24 << 20)
    var pendingRenders: Set<String> = []
    var lastZoomChange: CFTimeInterval = 0
    var zoomIsSettled = true
    var synchronousRenderDeadline: CFTimeInterval = 0

    var interaction: CanvasInteraction = .idle
    var guides: [AlignmentGuide] = []
    var connectorNodeId: String?
    var hoverTarget: CanvasHitTarget = .empty
    var draftNode: BoardNode?
    var inlineEditor: CanvasInlineEditor?
    var editingFrame: CGRect?
    var isSpaceHeld = false
    var nudgeOffset = CGVector.zero
    var nudgeIds: Set<String> = []
    var nudgeTask: Task<Void, Never>?
    var displayLink: CADisplayLink?
    var viewportAnimation: ViewportAnimation?
    var lastPointerWorld: CGPoint?
    var contextMenuWorld: CGPoint?
    var accessibilityElements: [String: NSAccessibilityElement] = [:]
    var publishedZoomPercent = -1
    var publishedEmptiness: Bool?

    init(factory: BoardNodeFactory = .live) {
        self.factory = factory
        palette = CanvasPalette.resolve(for: NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing())
        super.init(frame: .zero)
        editor.changeHandler = { [weak self] _ in
            self?.rebuildScene()
        }
        configureLayers()
        registerForDraggedTypes([ObjectDropReading.pasteboardType])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(CanvasStrings.Accessibility.board)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemColorsDidChange(_:)),
            name: NSColor.systemColorsDidChangeNotification,
            object: nil
        )
    }

    var typeCatalog = TypeCatalog.research {
        didSet {
            guard typeCatalog != oldValue else {
                return
            }
            applyPalette()
            cardImages.removeAll()
            invalidateAllHandles()
            syncLayers()
        }
    }

    @objc private func systemColorsDidChange(_ notification: Notification) {
        applyPalette()
        cardImages.removeAll()
        labelImages.removeAll()
        invalidateAllHandles()
        syncLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override var isFlipped: Bool {
        true
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    var backingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    private func configureLayers() {
        wantsLayer = true
        layerHost.frame = bounds
        layerHost.autoresizingMask = [.width, .height]
        addSubview(layerHost)
        let root = layerHost.rootLayer
        root.addSublayer(dotGrid.layer)
        worldLayer.anchorPoint = .zero
        worldLayer.position = .zero
        worldLayer.bounds = .zero
        root.addSublayer(worldLayer)
        for container in [sectionsLayer, edgesLayer, cardsLayer, worldOverlayLayer] {
            container.anchorPoint = .zero
            container.bounds = .zero
            worldLayer.addSublayer(container)
        }
        worldOverlayLayer.addSublayer(connectionPreview.container)
        connectionPreview.container.isHidden = true
        root.addSublayer(screenOverlayLayer)
        guidesLayer.fillColor = nil
        guidesLayer.lineWidth = 1
        screenOverlayLayer.addSublayer(guidesLayer)
        rubberBandLayer.lineWidth = 1
        rubberBandLayer.isHidden = true
        screenOverlayLayer.addSublayer(rubberBandLayer)
        screenOverlayLayer.addSublayer(connectorHandles.layer)
        applyPalette()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        updateContentsScale()
        applyPalette()
        placeInitialViewportIfNeeded()
        syncLayers()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            finishEditing(commit: true)
            flushNudge()
            displayLink?.invalidate()
            displayLink = nil
            editor.discardUndoHistory()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
        cardImages.removeAll()
        labelImages.removeAll()
        invalidateAllHandles()
        syncLayers()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPalette()
        invalidateAllHandles()
        syncLayers()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeInitialViewportIfNeeded()
        syncLayers()
    }

    private func updateContentsScale() {
        let scale = backingScale
        layerHost.rootLayer.contentsScale = scale
        connectorHandles.setContentsScale(scale)
        guidesLayer.contentsScale = scale
        rubberBandLayer.contentsScale = scale
        connectionPreview.setContentsScale(scale)
        for handle in edgeHandles.values {
            handle.setContentsScale(scale)
        }
    }

    func applyPalette() {
        palette = CanvasPalette.resolve(for: effectiveAppearance, catalog: typeCatalog)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layerHost.rootLayer.backgroundColor = palette.background
        dotGrid.setColor(palette.gridDot)
        guidesLayer.strokeColor = palette.accent
        rubberBandLayer.fillColor = palette.accentFill
        rubberBandLayer.strokeColor = palette.accent.copy(alpha: 0.55)
        connectionPreview.applyStyle(color: palette.accent, lineWidth: 1.5)
        CATransaction.commit()
    }

    func invalidateAllHandles() {
        for handle in cardHandles.values {
            handle.sceneVersion = -1
            handle.renderedFace = nil
            handle.invalidateRing()
        }
        for handle in sectionHandles.values {
            handle.sceneVersion = -1
            handle.styleKey = nil
            handle.labelKey = nil
        }
        for handle in edgeHandles.values {
            handle.styleKey = nil
            handle.labelKey = nil
        }
    }

    func apply(document: BoardDocument) {
        if document.path != documentPath {
            documentPath = document.path
            lastRevision = document.revision
            nudgeTask?.cancel()
            nudgeIds = []
            nudgeOffset = .zero
            cancelInteraction()
            finishEditing(commit: false)
            draftNode = nil
            editor.reset(to: BoardContent(document: document))
            needsInitialPlacement = true
            rebuildScene()
            placeInitialViewportIfNeeded()
            syncLayers()
            return
        }
        guard document.revision != lastRevision else { return }
        lastRevision = document.revision
        let outcome = editor.receive(BoardContent(document: document))
        switch outcome {
        case .unchanged, .staleEcho:
            return
        case .cardsRefreshed:
            rebuildScene()
        case .external(let inserted, _):
            applyExternalChange(inserted: inserted)
        }
    }

    private func applyExternalChange(inserted: Set<String>) {
        if let active = inlineEditor, !active.isDraft, !editedElementExists(active.target) {
            finishEditing(commit: false)
        }
        if !interactionTargetsExist() {
            cancelInteraction()
        }
        rebuildScene()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        var delay: CFTimeInterval = 0
        for id in inserted.sorted() {
            if let handle = cardHandles[id] {
                CanvasLayers.appear(handle.container, delay: delay)
                delay = min(delay + 0.03, 0.15)
            } else if let handle = sectionHandles[id] {
                CanvasLayers.appear(handle.body, delay: delay)
            }
        }
    }

    private func interactionTargetsExist() -> Bool {
        let content = editor.content
        switch interaction {
        case .idle, .panning, .selecting:
            return true
        case .pressing(let press):
            return content.node(withId: press.nodeId) != nil
        case .moving(let session):
            return session.ids.allSatisfy { content.node(withId: $0) != nil || $0 == draftNode?.id }
        case .resizing(let session):
            return content.node(withId: session.nodeId) != nil || session.nodeId == draftNode?.id
        case .connecting(let session):
            return content.node(withId: session.sourceId) != nil
        }
    }

    private func editedElementExists(_ target: CanvasInlineEditor.Target) -> Bool {
        if let nodeId = target.nodeId {
            return editor.content.node(withId: nodeId) != nil
        }
        if let edgeId = target.edgeId {
            return editor.content.edge(withId: edgeId) != nil
        }
        return false
    }

    func rebuildScene() {
        scene = CanvasScene(content: editor.content, draft: draftNode, version: scene.version + 1)
        displayFrames = scene.frames
        edgeCurves = Array(repeating: nil, count: scene.edges.count)
        edgeKeys = Array(repeating: nil, count: scene.edges.count)
        edgeLabelFrames = Array(repeating: nil, count: scene.edges.count)
        edgeExtents = Array(repeating: .null, count: scene.edges.count)
        reapplyInteractionFrames()
        removeStaleHandles()
        syncLayers()
        publishState()
        invalidateAccessibilityChildren()
    }

    private func reapplyInteractionFrames() {
        switch interaction {
        case .moving(let session):
            for (id, start) in session.startFrames {
                if let index = scene.indexById[id] {
                    displayFrames[index] = start.offsetBy(session.offset)
                }
            }
        case .resizing(let session):
            if let index = scene.indexById[session.nodeId] {
                displayFrames[index] = session.frame
            }
        default:
            break
        }
        if let editingFrame, let id = editingNodeId, let index = scene.indexById[id] {
            displayFrames[index] = editingFrame
        }
        if !nudgeIds.isEmpty {
            for id in nudgeIds {
                if let index = scene.indexById[id] {
                    displayFrames[index] = scene.frames[index].offsetBy(nudgeOffset)
                }
            }
        }
    }

    private func removeStaleHandles() {
        for (id, handle) in cardHandles where scene.indexById[id] == nil || scene.nodes[scene.indexById[id] ?? 0].isSection {
            cardHandles.removeValue(forKey: id)
            recycle(handle)
        }
        for (id, handle) in sectionHandles where scene.indexById[id] == nil || !scene.nodes[scene.indexById[id] ?? 0].isSection {
            handle.body.removeFromSuperlayer()
            sectionHandles.removeValue(forKey: id)
        }
        for (id, handle) in edgeHandles where scene.edgeIndexById[id] == nil {
            handle.container.removeFromSuperlayer()
            edgeHandles.removeValue(forKey: id)
        }
    }

    func placeInitialViewportIfNeeded() {
        guard needsInitialPlacement, bounds.width > 1, bounds.height > 1 else { return }
        needsInitialPlacement = false
        if let content = editor.content.contentBounds {
            viewport = CanvasViewport.opening(content, in: bounds.size)
        } else {
            viewport = CanvasViewport().centered(on: .zero, in: bounds.size)
        }
        publishState()
    }

    var selection: CanvasSelection {
        get { editor.selection }
        set {
            guard newValue != editor.selection else { return }
            editor.selection = newValue
            selectionDidChange()
        }
    }

    func selectionDidChange() {
        syncLayers()
        invalidateAccessibilityChildren()
    }

    func publishState() {
        guard let controller else { return }
        let percent = Int((viewport.scale * 100).rounded())
        if percent != publishedZoomPercent {
            publishedZoomPercent = percent
            controller.zoomScale = viewport.scale
        }
        let empty = scene.nodes.isEmpty
        if empty != publishedEmptiness {
            publishedEmptiness = empty
            controller.isEmpty = empty
        }
    }

    var visibleWorldRect: CGRect {
        viewport.visibleWorldRect(in: bounds.size)
    }

    var currentBucket: CGFloat {
        CardRenderer.scaleBucket(for: viewport.scale)
    }

    func setViewport(_ newViewport: CanvasViewport, animated: Bool = false) {
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, window != nil {
            viewportAnimation = ViewportAnimation(from: viewport, to: newViewport, start: CACurrentMediaTime(), duration: 0.25)
            ensureDisplayLink()
            return
        }
        viewportAnimation = nil
        applyViewport(newViewport)
    }

    private func applyViewport(_ newViewport: CanvasViewport) {
        guard newViewport != viewport else { return }
        if newViewport.scale != viewport.scale {
            lastZoomChange = CACurrentMediaTime()
            zoomIsSettled = false
            ensureDisplayLink()
        }
        viewport = newViewport
        syncLayers()
        publishState()
    }

    func ensureDisplayLink() {
        if displayLink == nil, window != nil {
            let link = displayLink(target: self, selector: #selector(displayTick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        displayLink?.isPaused = false
    }

    @objc private func displayTick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        var busy = false
        if let animation = viewportAnimation {
            let progress = min(1, (now - animation.start) / animation.duration)
            let eased = 1 - pow(1 - progress, 3)
            applyViewport(CanvasViewport.interpolate(from: animation.from, to: animation.to, progress: eased, size: bounds.size))
            if progress >= 1 {
                viewportAnimation = nil
                applyViewport(animation.to)
            } else {
                busy = true
            }
        }
        if !zoomIsSettled {
            if now - lastZoomChange >= Self.zoomSettleDelay {
                zoomIsSettled = true
                syncLayers()
            } else {
                busy = true
            }
        }
        if !pendingRenders.isEmpty {
            processRenderQueue(until: CACurrentMediaTime() + Self.queuedRenderBudget)
            busy = busy || !pendingRenders.isEmpty
        }
        if !busy {
            link.isPaused = true
        }
    }

    func syncLayers() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        synchronousRenderDeadline = CACurrentMediaTime() + Self.synchronousRenderBudget
        worldLayer.setAffineTransform(viewport.transform)
        dotGrid.update(viewport: viewport, size: bounds.size)
        let visible = visibleWorldRect
        let margin = max(visible.width, visible.height) * Self.cullingMargin
        let culling = visible.insetBy(dx: -margin, dy: -margin)
        syncSections(in: culling)
        syncCards(in: culling)
        syncEdges(in: culling)
        syncOverlays()
        inlineEditor?.updatePlacement(viewport: viewport)
        CATransaction.commit()
        if !pendingRenders.isEmpty {
            ensureDisplayLink()
        }
    }

    private func syncSections(in culling: CGRect) {
        let selected = editor.selection.nodeIds
        let highlighted = connectionTargetId
        for (rank, index) in scene.sectionIndices.enumerated() {
            let node = scene.nodes[index]
            let frame = displayFrames[index]
            let handle = sectionHandles[node.id] ?? makeSectionHandle(for: node.id)
            let isVisible = frame.insetBy(dx: 0, dy: -40).intersects(culling)
            handle.body.isHidden = !isVisible
            guard isVisible else { continue }
            handle.body.zPosition = CGFloat(rank)
            if handle.frame != frame {
                handle.place(frame)
            }
            let style = SectionStyleKey(
                color: node.color,
                selected: selected.contains(node.id),
                highlighted: highlighted == node.id,
                scale: viewport.scale,
                isDark: palette.isDark
            )
            if handle.styleKey != style {
                handle.styleKey = style
                let colors = palette.sectionColors(for: node.color)
                handle.body.backgroundColor = style.highlighted ? palette.accentFill : colors.fill
                handle.body.borderColor = style.selected || style.highlighted ? palette.accent : colors.border
                handle.body.borderWidth = style.selected ? 2 / viewport.scale : max(1 / (viewport.scale * backingScale), 0.5 / viewport.scale)
            }
            let labelText = sectionLabelText(node)
            let key = LabelImageKey(text: labelText, color: node.color, isEdge: false, bucket: currentBucket, isDark: palette.isDark)
            if handle.labelKey != key, zoomIsSettled || handle.labelKey == nil || handle.labelKey?.text != labelText || handle.labelKey?.color != node.color {
                let rendered = labelImage(for: key)
                handle.setLabel(image: rendered?.image, size: rendered?.size ?? .zero, key: key)
            }
            handle.label.isHidden = isEditingLabel(ofSection: node.id)
        }
    }

    func sectionLabelText(_ node: BoardNode) -> String {
        let label = node.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return label.isEmpty ? CanvasStrings.Content.defaultSectionLabel : label
    }

    private func makeSectionHandle(for id: String) -> SectionLayerHandle {
        let handle = SectionLayerHandle()
        sectionHandles[id] = handle
        sectionsLayer.addSublayer(handle.body)
        return handle
    }

    func sectionLabelFrame(at index: Int) -> CGRect? {
        let node = scene.nodes[index]
        guard node.isSection else { return nil }
        let size = labelSize(text: sectionLabelText(node), color: node.color, isEdge: false)
        let frame = displayFrames[index]
        return CGRect(x: frame.minX + 2, y: frame.minY - size.height - 5, width: min(size.width, max(frame.width - 4, 0)), height: size.height)
    }

    func labelSize(text: String, color: String?, isEdge: Bool) -> CGSize {
        let key = LabelImageKey(text: text, color: color, isEdge: isEdge, bucket: 0, isDark: false)
        if let size = labelSizes[key] {
            return size
        }
        let font = isEdge ? CardRenderer.edgeLabelFont : CardRenderer.sectionLabelFont
        let textSize = NSAttributedString(string: text, attributes: [.font: font])
            .boundingRect(with: CGSize(width: 2000, height: 200), options: [.usesLineFragmentOrigin]).size
        let padding = isEdge ? CGSize(width: 7, height: 3) : CGSize(width: 1, height: 0)
        let size = CGSize(width: ceil(textSize.width) + padding.width * 2, height: ceil(textSize.height) + padding.height * 2)
        if labelSizes.count > 4000 {
            labelSizes.removeAll()
        }
        labelSizes[key] = size
        return size
    }

    func labelImage(for key: LabelImageKey) -> (image: CGImage, size: CGSize)? {
        let size = labelSize(text: key.text, color: key.color, isEdge: key.isEdge)
        if let cached = labelImages.image(for: key) {
            return (cached, size)
        }
        let rendered: (image: CGImage, size: CGSize)?
        if key.isEdge {
            rendered = CardRenderer.labelImage(
                text: key.text,
                font: CardRenderer.edgeLabelFont,
                color: palette.secondaryText,
                pill: (palette.labelPill, palette.cardBorder),
                bucket: key.bucket,
                backingScale: backingScale,
                palette: palette
            )
        } else {
            rendered = CardRenderer.labelImage(
                text: key.text,
                font: CardRenderer.sectionLabelFont,
                color: palette.sectionColors(for: key.color).label,
                pill: nil,
                bucket: key.bucket,
                backingScale: backingScale,
                palette: palette
            )
        }
        guard let rendered else { return nil }
        labelImages.insert(rendered.image, for: key)
        return (rendered.image, size)
    }

    private func syncCards(in culling: CGRect) {
        let selected = editor.selection.nodeIds
        let highlighted = connectionTargetId
        let bucket = currentBucket
        let movingIds = movingNodeIds
        for index in scene.cardIndices {
            let node = scene.nodes[index]
            let frame = displayFrames[index]
            guard frame.intersects(culling) else {
                if let handle = cardHandles.removeValue(forKey: node.id) {
                    recycle(handle)
                }
                continue
            }
            let handle = cardHandles[node.id] ?? dequeueCardHandle(for: node.id)
            let zIndex = movingIds.contains(node.id) ? index + scene.nodes.count : index
            if handle.zIndex != zIndex {
                handle.zIndex = zIndex
                handle.container.zPosition = CGFloat(zIndex)
            }
            if handle.frame != frame {
                handle.place(frame)
            }
            let sizeMatches = handle.renderedFace.map { CGFloat($0.width) == frame.width && CGFloat($0.height) == frame.height } ?? false
            let upToDate = sizeMatches
                && handle.sceneVersion == scene.version
                && handle.renderedBucket == bucket
                && handle.renderedDark == palette.isDark
            if !upToDate, var face = scene.faces[index] {
                face.width = Int64(frame.width.rounded())
                face.height = Int64(frame.height.rounded())
                ensureImage(on: handle, nodeId: node.id, face: face, bucket: bucket)
            }
            handle.updateRing(
                selected: selected.contains(node.id),
                highlighted: highlighted == node.id,
                scale: viewport.scale,
                palette: palette
            )
        }
    }

    var movingNodeIds: Set<String> {
        if case .moving(let session) = interaction {
            return session.ids
        }
        return []
    }

    var connectionTargetId: String? {
        if case .connecting(let session) = interaction {
            return session.targetId
        }
        return nil
    }

    private func dequeueCardHandle(for id: String) -> CardLayerHandle {
        let handle = cardPool.popLast() ?? {
            let created = CardLayerHandle()
            cardsLayer.addSublayer(created.container)
            return created
        }()
        handle.nodeId = id
        handle.container.isHidden = false
        cardHandles[id] = handle
        return handle
    }

    private func recycle(_ handle: CardLayerHandle) {
        if let id = handle.nodeId {
            pendingRenders.remove(id)
        }
        handle.prepareForReuse()
        handle.container.isHidden = true
        cardPool.append(handle)
    }

    private func ensureImage(on handle: CardLayerHandle, nodeId: String, face: CardFace, bucket: CGFloat) {
        let isCurrent = handle.sceneVersion == scene.version
            && handle.renderedDark == palette.isDark
            && handle.renderedFace?.width == face.width
            && handle.renderedFace?.height == face.height
        if isCurrent, handle.renderedBucket == bucket {
            return
        }
        let faceMatches = handle.renderedFace == face && handle.renderedDark == palette.isDark
        if faceMatches {
            handle.sceneVersion = scene.version
            let ratio = max(handle.renderedBucket, bucket) / max(min(handle.renderedBucket, bucket), 0.001)
            if handle.renderedBucket == bucket || (!zoomIsSettled && ratio < 2.1) {
                return
            }
        }
        let key = CardImageKey(face: face, bucket: bucket, isDark: palette.isDark)
        if let image = cardImages.image(for: key) {
            handle.showImage(image, face: face, bucket: bucket, isDark: palette.isDark)
            handle.sceneVersion = scene.version
            pendingRenders.remove(nodeId)
            return
        }
        if !faceMatches, CACurrentMediaTime() < synchronousRenderDeadline {
            renderCard(handle: handle, nodeId: nodeId, face: face, key: key)
            return
        }
        if !faceMatches {
            handle.showPlaceholder(palette: palette)
        }
        pendingRenders.insert(nodeId)
    }

    private func renderCard(handle: CardLayerHandle, nodeId: String, face: CardFace, key: CardImageKey) {
        guard let image = CardRenderer.cardImage(for: face, bucket: key.bucket, backingScale: backingScale, palette: palette) else { return }
        cardImages.insert(image, for: key)
        handle.showImage(image, face: face, bucket: key.bucket, isDark: key.isDark)
        handle.sceneVersion = scene.version
        pendingRenders.remove(nodeId)
    }

    private func processRenderQueue(until deadline: CFTimeInterval) {
        let center = visibleWorldRect.center
        let ordered = pendingRenders.compactMap { id -> (String, CGFloat)? in
            guard let index = scene.indexById[id], cardHandles[id] != nil else { return nil }
            return (id, displayFrames[index].center.distance(to: center))
        }
        .sorted { $0.1 < $1.1 }
        pendingRenders = Set(ordered.map(\.0))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bucket = currentBucket
        for (id, _) in ordered {
            guard CACurrentMediaTime() < deadline else { break }
            guard let index = scene.indexById[id], let handle = cardHandles[id], let face = scene.faces[index] else {
                pendingRenders.remove(id)
                continue
            }
            let key = CardImageKey(face: face, bucket: bucket, isDark: palette.isDark)
            if let image = cardImages.image(for: key) {
                handle.showImage(image, face: face, bucket: bucket, isDark: palette.isDark)
                handle.sceneVersion = scene.version
                pendingRenders.remove(id)
            } else {
                renderCard(handle: handle, nodeId: id, face: face, key: key)
            }
        }
        CATransaction.commit()
    }

    var edgeLineWidth: CGFloat {
        max(1.25, 1 / viewport.scale)
    }

    private func syncEdges(in culling: CGRect) {
        let selectedEdges = editor.selection.edgeIds
        let lineWidth = zoomIsSettled ? edgeLineWidth : nil
        for index in scene.edges.indices {
            guard let endpoints = scene.edgeEndpoints[index] else {
                edgeHandles[scene.edges[index].id]?.container.isHidden = true
                continue
            }
            let source = displayFrames[endpoints.from]
            let target = displayFrames[endpoints.to]
            if edgeKeys[index]?.source != source || edgeKeys[index]?.target != target {
                let edge = scene.edges[index]
                let key = EdgeGeometryKey(source: source, target: target, fromSide: edge.fromSide, toSide: edge.toSide)
                let curve = EdgeCurve.between(source: source, target: target, edge: edge)
                edgeKeys[index] = key
                edgeCurves[index] = curve
                let labelText = scene.edgeLabels[index]
                if labelText.isEmpty {
                    edgeLabelFrames[index] = nil
                    edgeExtents[index] = curve.bounds
                } else {
                    let size = labelSize(text: labelText, color: nil, isEdge: true)
                    let mid = curve.midpoint
                    let labelFrame = CGRect(x: mid.x - size.width / 2, y: mid.y - size.height / 2, width: size.width, height: size.height)
                    edgeLabelFrames[index] = labelFrame
                    edgeExtents[index] = curve.bounds.union(labelFrame)
                }
            }
            let edgeId = scene.edges[index].id
            guard edgeExtents[index].intersects(culling), let curve = edgeCurves[index], let key = edgeKeys[index] else {
                edgeHandles[edgeId]?.container.isHidden = true
                continue
            }
            let handle = edgeHandles[edgeId] ?? makeEdgeHandle(for: edgeId)
            handle.container.isHidden = false
            if handle.geometryKey != key {
                handle.geometryKey = key
                handle.apply(curve: curve)
            }
            let color = scene.edges[index].color
            let style = EdgeStyleKey(
                color: color,
                selected: selectedEdges.contains(edgeId),
                lineWidth: lineWidth ?? handle.styleKey?.lineWidth ?? edgeLineWidth,
                isDark: palette.isDark
            )
            if handle.styleKey != style {
                handle.styleKey = style
                let stroke = style.selected ? palette.accent : palette.edgeColor(for: color)
                handle.applyStyle(color: stroke, lineWidth: style.selected ? style.lineWidth * 1.6 : style.lineWidth)
            }
            syncEdgeLabel(handle: handle, text: scene.edgeLabels[index], frame: edgeLabelFrames[index], edgeId: edgeId)
        }
    }

    private func syncEdgeLabel(handle: EdgeLayerHandle, text: String, frame: CGRect?, edgeId: String) {
        guard !text.isEmpty, let frame, !isEditingLabel(ofEdge: edgeId) else {
            handle.label.isHidden = true
            return
        }
        handle.label.isHidden = false
        handle.label.frame = frame
        let key = LabelImageKey(text: text, color: nil, isEdge: true, bucket: currentBucket, isDark: palette.isDark)
        if handle.labelKey != key, zoomIsSettled || handle.labelKey?.text != text || handle.labelKey == nil {
            handle.labelKey = key
            handle.label.contents = labelImage(for: key)?.image
        }
    }

    private func makeEdgeHandle(for id: String) -> EdgeLayerHandle {
        let handle = EdgeLayerHandle()
        handle.setContentsScale(backingScale)
        edgeHandles[id] = handle
        edgesLayer.addSublayer(handle.container)
        return handle
    }

    func syncOverlays() {
        let scale = viewport.scale
        if guides.isEmpty {
            guidesLayer.path = nil
        } else {
            let path = CGMutablePath()
            for guide in guides {
                switch guide.orientation {
                case .vertical:
                    path.move(to: viewport.viewPoint(CGPoint(x: guide.position, y: guide.start - 12 / scale)))
                    path.addLine(to: viewport.viewPoint(CGPoint(x: guide.position, y: guide.end + 12 / scale)))
                case .horizontal:
                    path.move(to: viewport.viewPoint(CGPoint(x: guide.start - 12 / scale, y: guide.position)))
                    path.addLine(to: viewport.viewPoint(CGPoint(x: guide.end + 12 / scale, y: guide.position)))
                }
            }
            guidesLayer.path = path
        }
        if case .selecting(let band) = interaction {
            rubberBandLayer.isHidden = false
            rubberBandLayer.path = CGPath(rect: viewport.viewRect(band.rect).insetBy(dx: 0.5, dy: 0.5), transform: nil)
        } else {
            rubberBandLayer.isHidden = true
        }
        syncConnectorHandles()
        syncConnectionPreview()
    }

    private func syncConnectorHandles() {
        let activeSide: CanvasSide?
        let nodeId: String?
        switch interaction {
        case .idle:
            nodeId = connectorNodeId
            if case .connector(_, let side) = hoverTarget {
                activeSide = side
            } else {
                activeSide = nil
            }
        case .connecting(let session):
            nodeId = session.sourceId
            activeSide = session.side
        default:
            nodeId = nil
            activeSide = nil
        }
        guard let nodeId, let index = scene.indexById[nodeId], inlineEditor == nil, viewport.scale >= 0.2 else {
            connectorHandles.hide()
            return
        }
        var centers: [CanvasSide: CGPoint] = [:]
        for side in CanvasSide.allCases {
            if case .connecting = interaction, side != activeSide {
                continue
            }
            centers[side] = viewport.viewPoint(CanvasHitTesting.connectorCenter(for: side, on: displayFrames[index], scale: viewport.scale))
        }
        connectorHandles.show(centers: centers, active: activeSide, palette: palette)
    }

    private func syncConnectionPreview() {
        guard case .connecting(let session) = interaction, let sourceIndex = scene.indexById[session.sourceId] else {
            connectionPreview.container.isHidden = true
            return
        }
        let source = displayFrames[sourceIndex]
        let curve: EdgeCurve
        if let targetId = session.targetId, let targetIndex = scene.indexById[targetId] {
            let target = displayFrames[targetIndex]
            let sides = EdgeRouting.sidesForNewEdge(from: source, side: session.side, to: target)
            curve = EdgeCurve(from: sides.from.anchor(on: source), fromSide: sides.from, to: sides.to.anchor(on: target), toSide: sides.to)
        } else {
            let start = session.side.anchor(on: source)
            let toSide = EdgeRouting.facingSide(of: CGRect(origin: session.currentWorld, size: .zero).insetBy(dx: -1, dy: -1), toward: start)
            curve = EdgeCurve(from: start, fromSide: session.side, to: session.currentWorld, toSide: toSide)
        }
        connectionPreview.container.isHidden = false
        connectionPreview.apply(curve: curve)
        connectionPreview.applyStyle(color: palette.accent, lineWidth: max(1.5, 1.5 / viewport.scale))
    }

    func hitTestScene() -> CanvasHitTestScene {
        var labels: [String: CGRect] = [:]
        for index in scene.sectionIndices {
            if let frame = sectionLabelFrame(at: index) {
                labels[scene.nodes[index].id] = frame
            }
        }
        var edges: [EdgeHitShape] = []
        edges.reserveCapacity(scene.edges.count)
        for (index, edge) in scene.edges.enumerated() {
            if let curve = edgeCurves[index] {
                edges.append(EdgeHitShape(id: edge.id, curve: curve, labelFrame: edgeLabelFrames[index]))
            } else if let from = scene.indexById[edge.fromNode], let to = scene.indexById[edge.toNode] {
                edges.append(EdgeHitShape(id: edge.id, curve: EdgeCurve.between(source: displayFrames[from], target: displayFrames[to], edge: edge), labelFrame: nil))
            }
        }
        return CanvasHitTestScene(
            nodes: scene.nodes,
            frames: displayFrames,
            sectionLabelFrames: labels,
            edges: edges,
            connectorNodeId: inlineEditor == nil && viewport.scale >= 0.2 ? connectorNodeId : nil,
            scale: viewport.scale
        )
    }

    func hitTest(world: CGPoint) -> CanvasHitTarget {
        CanvasHitTesting.hitTest(world, in: hitTestScene())
    }
}
