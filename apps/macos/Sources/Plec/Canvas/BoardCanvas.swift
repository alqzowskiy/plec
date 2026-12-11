import Observation
import PlecCore
import SwiftUI

@Observable
final class BoardCanvasController {
    var zoomScale: CGFloat = 1
    var isEmpty = false
    @ObservationIgnored weak var canvasView: BoardCanvasView?

    func zoomIn() {
        canvasView?.zoomIn()
    }

    func zoomOut() {
        canvasView?.zoomOut()
    }

    func resetZoom() {
        canvasView?.resetZoom()
    }

    func zoomToFit() {
        canvasView?.zoomToFit()
    }

    func addNote() {
        canvasView?.addNoteFromControls()
    }

    func addSection() {
        canvasView?.addSectionFromControls()
    }
}

struct BoardCanvas: View {
    private let document: BoardDocument
    private let onCommit: ([BoardNode], [BoardEdge]) -> Void
    private let onOpenObject: (String) -> Void
    @State private var controller = BoardCanvasController()

    init(
        document: BoardDocument,
        onCommit: @escaping ([BoardNode], [BoardEdge]) -> Void,
        onOpenObject: @escaping (String) -> Void
    ) {
        self.document = document
        self.onCommit = onCommit
        self.onOpenObject = onOpenObject
    }

    var body: some View {
        BoardCanvasRepresentable(
            document: document,
            controller: controller,
            onCommit: onCommit,
            onOpenObject: onOpenObject
        )
        .overlay {
            if controller.isEmpty {
                BoardCanvasEmptyState()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            BoardCanvasControls(controller: controller)
                .padding(.bottom, 16)
        }
        .animation(Motion.gentle, value: controller.isEmpty)
    }
}

struct BoardCanvasRepresentable: NSViewRepresentable {
    let document: BoardDocument
    let controller: BoardCanvasController
    let onCommit: ([BoardNode], [BoardEdge]) -> Void
    let onOpenObject: (String) -> Void

    func makeNSView(context: Context) -> BoardCanvasView {
        let view = BoardCanvasView()
        view.commitHandler = onCommit
        view.openObjectHandler = onOpenObject
        view.controller = controller
        controller.canvasView = view
        view.typeCatalog = context.environment.typeCatalog
        view.apply(document: document)
        return view
    }

    func updateNSView(_ view: BoardCanvasView, context: Context) {
        view.commitHandler = onCommit
        view.openObjectHandler = onOpenObject
        if view.controller !== controller {
            view.controller = controller
            controller.canvasView = view
        }
        if view.typeCatalog != context.environment.typeCatalog {
            view.typeCatalog = context.environment.typeCatalog
        }
        view.apply(document: document)
    }
}

struct BoardCanvasControls: View {
    let controller: BoardCanvasController

    var body: some View {
        Group {
            HStack(spacing: 2) {
                CanvasControlButton(symbol: "minus", label: CanvasStrings.Controls.zoomOut) {
                    controller.zoomOut()
                }
                Button {
                    controller.resetZoom()
                } label: {
                    Text(controller.zoomScale, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 46, minHeight: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(CanvasStrings.Controls.resetZoom)
                .accessibilityLabel(CanvasStrings.Controls.resetZoom)
                CanvasControlButton(symbol: "plus", label: CanvasStrings.Controls.zoomIn) {
                    controller.zoomIn()
                }
                CanvasControlButton(symbol: "arrow.up.left.and.arrow.down.right", label: CanvasStrings.Controls.zoomToFit) {
                    controller.zoomToFit()
                }
                Divider()
                    .frame(height: 16)
                    .padding(.horizontal, 4)
                CanvasControlButton(symbol: "note.text.badge.plus", label: CanvasStrings.Controls.addNote) {
                    controller.addNote()
                }
                CanvasControlButton(symbol: "rectangle.dashed", label: CanvasStrings.Controls.addSection) {
                    controller.addSection()
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .panelSurface(cornerRadius: Metrics.cornerMedium)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(CanvasStrings.Controls.controlsLabel)
    }
}

private struct CanvasControlButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background {
                    Circle()
                        .fill(.primary.opacity(isHovered ? 0.07 : 0))
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) {
                isHovered = hovering
            }
        }
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct BoardCanvasEmptyState: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.on.square.dashed")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
            Text(CanvasStrings.Content.emptyTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(CanvasStrings.Content.emptyMessage)
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .padding(32)
        .accessibilityElement(children: .combine)
    }
}
