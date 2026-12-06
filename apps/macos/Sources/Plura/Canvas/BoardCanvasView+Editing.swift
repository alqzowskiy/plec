import AppKit
import PluraCore

extension BoardCanvasView {
    var editingNodeId: String? {
        inlineEditor?.target.nodeId
    }

    func isEditingLabel(ofSection id: String) -> Bool {
        inlineEditor?.target == .sectionLabel(id)
    }

    func isEditingLabel(ofEdge id: String) -> Bool {
        inlineEditor?.target == .edgeLabel(id)
    }

    func createDraftNote(at world: CGPoint, text: String = "") {
        finishEditing(commit: true)
        let note = factory.note(centeredAt: world, text: text)
        draftNode = note
        selection = .empty
        rebuildScene()
        beginEditingNote(note.id)
    }

    func createDraftSection(frame: CGRect) {
        finishEditing(commit: true)
        let section = factory.section(frame: frame, label: CanvasStrings.Content.defaultSectionLabel)
        draftNode = section
        rebuildScene()
        beginEditingSectionLabel(section.id)
    }

    func beginEditingNote(_ id: String) {
        guard let index = scene.indexById[id], scene.nodes[index].kind == .text else { return }
        finishEditing(commit: true)
        let node = scene.nodes[index]
        let frame = displayFrames[index]
        let inner = frame.insetBy(dx: CardRenderer.horizontalPadding, dy: CardRenderer.verticalPadding)
        let colors = palette.cardColors(for: node.color)
        let editor = CanvasInlineEditor(
            target: .note(id),
            isDraft: draftNode?.id == id,
            text: node.text ?? "",
            worldFrame: inner,
            style: CanvasInlineEditor.Style(
                font: CardRenderer.noteFont,
                textColor: palette.primaryText,
                background: colors.fill,
                alignment: .natural,
                cornerRadius: 0,
                inset: .zero,
                lineHeight: CardRenderer.lineHeight(of: CardRenderer.noteFont)
            ),
            commitsOnReturn: false
        )
        editor.onTextChange = { [weak self] editor in
            self?.growNoteIfNeeded(editor)
        }
        start(editor)
    }

    func beginEditingSectionLabel(_ id: String) {
        guard let index = scene.indexById[id], scene.nodes[index].isSection else { return }
        finishEditing(commit: true)
        let node = scene.nodes[index]
        let frame = displayFrames[index]
        let font = CardRenderer.sectionLabelFont
        let lineHeight = CardRenderer.lineHeight(of: font)
        let width = max(frame.width - 4, 120)
        let editor = CanvasInlineEditor(
            target: .sectionLabel(id),
            isDraft: draftNode?.id == id,
            text: node.label ?? "",
            worldFrame: CGRect(x: frame.minX + 2, y: frame.minY - lineHeight - 5, width: width, height: lineHeight),
            style: CanvasInlineEditor.Style(
                font: font,
                textColor: palette.sectionColors(for: node.color).label,
                background: palette.background,
                alignment: .natural,
                cornerRadius: 0,
                inset: .zero,
                lineHeight: lineHeight
            ),
            commitsOnReturn: true
        )
        start(editor)
    }

    func beginEditingEdgeLabel(_ id: String) {
        guard let index = scene.edgeIndexById[id] else { return }
        finishEditing(commit: true)
        let edge = scene.edges[index]
        let curve = edgeCurves[index] ?? scene.indexById[edge.fromNode].flatMap { from in
            scene.indexById[edge.toNode].map { to in
                EdgeCurve.between(source: displayFrames[from], target: displayFrames[to], edge: edge)
            }
        }
        guard let curve else { return }
        let font = CardRenderer.edgeLabelFont
        let lineHeight = CardRenderer.lineHeight(of: font)
        let size = CGSize(width: 200, height: lineHeight + 8)
        let mid = curve.midpoint
        let editor = CanvasInlineEditor(
            target: .edgeLabel(id),
            isDraft: false,
            text: edge.label ?? "",
            worldFrame: CGRect(x: mid.x - size.width / 2, y: mid.y - size.height / 2, width: size.width, height: size.height),
            style: CanvasInlineEditor.Style(
                font: font,
                textColor: palette.primaryText,
                background: palette.labelPill,
                alignment: .center,
                cornerRadius: size.height / 2,
                inset: CGSize(width: 8, height: 4),
                lineHeight: lineHeight
            ),
            commitsOnReturn: true
        )
        selection = CanvasSelection(edgeIds: [id])
        start(editor)
    }

    private func start(_ editor: CanvasInlineEditor) {
        editor.onFinish = { [weak self] editor, text, commit in
            self?.editorDidFinish(editor, text: text, commit: commit)
        }
        inlineEditor = editor
        connectorNodeId = nil
        editor.install(in: self, viewport: viewport)
        syncLayers()
    }

    func finishEditing(commit: Bool) {
        inlineEditor?.finish(commit: commit, returningFocusTo: self)
    }

    private func growNoteIfNeeded(_ editor: CanvasInlineEditor) {
        guard case .note(let id) = editor.target, let index = scene.indexById[id] else { return }
        let needed = CardRenderer.noteTextHeight(editor.textView.string, width: editor.worldFrame.width, palette: palette)
        guard needed > editor.worldFrame.height else { return }
        let grown = ((needed + CardRenderer.verticalPadding * 2) / CanvasSnapping.gridSize).rounded(.up) * CanvasSnapping.gridSize
        var frame = displayFrames[index]
        frame.size.height = grown
        displayFrames[index] = frame
        editingFrame = frame
        editor.worldFrame = frame.insetBy(dx: CardRenderer.horizontalPadding, dy: CardRenderer.verticalPadding)
        syncLayers()
    }

    private func editorDidFinish(_ editor: CanvasInlineEditor, text: String, commit: Bool) {
        guard inlineEditor === editor else { return }
        inlineEditor = nil
        let grownFrame = editingFrame
        editingFrame = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var performed = false
        switch editor.target {
        case .note(let id):
            if editor.isDraft {
                let draft = draftNode
                draftNode = nil
                if commit, !trimmed.isEmpty, var node = draft, node.id == id {
                    node.text = text
                    if let grownFrame {
                        node.frame = grownFrame
                    }
                    performed = self.editor.perform(CanvasStrings.Undo.addNote, selecting: CanvasSelection(nodeIds: [id])) { content in
                        content.nodes.append(node)
                    }
                }
            } else if commit {
                performed = self.editor.perform(CanvasStrings.Undo.editNote) { content in
                    content.updateNode(id) { node in
                        node.text = text
                        if let grownFrame {
                            node.frame = grownFrame
                        }
                    }
                }
            }
        case .sectionLabel(let id):
            let label: String? = trimmed.isEmpty ? nil : trimmed
            if editor.isDraft {
                let draft = draftNode
                draftNode = nil
                if commit, var node = draft, node.id == id {
                    node.label = label
                    performed = self.editor.perform(CanvasStrings.Undo.addSection, selecting: CanvasSelection(nodeIds: [id])) { content in
                        content.insertSection(node)
                    }
                }
            } else if commit {
                performed = self.editor.perform(CanvasStrings.Undo.renameSection) { content in
                    content.updateNode(id) { $0.label = label }
                }
            }
        case .edgeLabel(let id):
            if commit {
                let label: String? = trimmed.isEmpty ? nil : trimmed
                performed = self.editor.perform(CanvasStrings.Undo.editArrowLabel) { content in
                    content.updateEdge(id) { $0.label = label }
                }
            }
        }
        if !performed {
            rebuildScene()
        }
    }
}
