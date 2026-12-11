import AppKit
import PlecCore

extension BoardCanvasView {
    func invalidateAccessibilityChildren() {
        guard !accessibilityElements.isEmpty else { return }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    override func accessibilityChildren() -> [Any]? {
        let visible = visibleWorldRect
        var children: [Any] = []
        var alive: Set<String> = []
        let selected = selection
        for index in scene.sectionIndices + scene.cardIndices {
            let frame = displayFrames[index]
            guard frame.intersects(visible) else { continue }
            let node = scene.nodes[index]
            let element = accessibilityElement(for: node.id)
            element.setAccessibilityRole(accessibilityRole(for: node))
            element.setAccessibilityLabel(accessibilityLabel(for: node))
            element.setAccessibilityFrameInParentSpace(viewport.viewRect(frame))
            element.setAccessibilitySelected(selected.contains(node: node.id))
            children.append(element)
            alive.insert(node.id)
        }
        for (index, edge) in scene.edges.enumerated() {
            guard let curve = edgeCurves[index], curve.bounds.intersects(visible) else { continue }
            let key = "edge:" + edge.id
            let element = accessibilityElement(for: key)
            element.setAccessibilityRole(.staticText)
            let source = scene.node(edge.fromNode).map(accessibilityName(for:)) ?? ""
            let target = scene.node(edge.toNode).map(accessibilityName(for:)) ?? ""
            var label = CanvasStrings.Accessibility.arrow(from: source, to: target)
            if let text = edge.label, !text.isEmpty {
                label += ", " + text
            }
            element.setAccessibilityLabel(label)
            let mid = curve.midpoint
            element.setAccessibilityFrameInParentSpace(viewport.viewRect(CGRect(x: mid.x - 8, y: mid.y - 8, width: 16, height: 16)))
            element.setAccessibilitySelected(selected.contains(edge: edge.id))
            children.append(element)
            alive.insert(key)
        }
        accessibilityElements = accessibilityElements.filter { alive.contains($0.key) }
        return children
    }

    private func accessibilityElement(for key: String) -> NSAccessibilityElement {
        if let element = accessibilityElements[key] {
            return element
        }
        let element = NSAccessibilityElement()
        element.setAccessibilityParent(self)
        accessibilityElements[key] = element
        return element
    }

    private func accessibilityRole(for node: BoardNode) -> NSAccessibility.Role {
        switch node.kind {
        case .object, .link: .button
        case .text: .staticText
        case .section: .group
        case .file: .staticText
        }
    }

    func accessibilityName(for node: BoardNode) -> String {
        switch node.kind {
        case .object:
            node.card?.title ?? CardFace(node: node).fallbackTitle
        case .text:
            String((node.text ?? "").prefix(80))
        case .section:
            sectionLabelText(node)
        case .file:
            node.file ?? ""
        case .link:
            node.url ?? ""
        }
    }

    private func accessibilityLabel(for node: BoardNode) -> String {
        switch node.kind {
        case .object:
            if let card = node.card {
                return CanvasStrings.Accessibility.object(type: palette.catalog.singularTitle(of: card.objectType), title: card.title)
            }
            return CanvasStrings.Accessibility.object(type: CanvasStrings.Content.missingObject, title: accessibilityName(for: node))
        case .text:
            let text = node.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return CanvasStrings.Accessibility.note(text.isEmpty ? CanvasStrings.Content.emptyNote : String(text.prefix(200)))
        case .section:
            return CanvasStrings.Accessibility.section(sectionLabelText(node))
        case .file:
            return CanvasStrings.Accessibility.file(node.file ?? "")
        case .link:
            return CanvasStrings.Accessibility.link(node.url ?? "")
        }
    }
}

extension CardFace {
    var fallbackTitle: String {
        if case .object(_, let fallback) = content {
            return fallback
        }
        return ""
    }
}
