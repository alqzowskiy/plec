import SwiftUI

struct MarkdownEditor: View {
    @Binding private var text: String
    private let linkSuggestions: @Sendable (String) async -> [LinkSuggestion]
    private let onOpenLink: (String) -> Void

    init(
        text: Binding<String>,
        linkSuggestions: @escaping @Sendable (String) async -> [LinkSuggestion],
        onOpenLink: @escaping (String) -> Void
    ) {
        _text = text
        self.linkSuggestions = linkSuggestions
        self.onOpenLink = onOpenLink
    }

    var body: some View {
        MarkdownEditorRepresentable(text: $text, linkSuggestions: linkSuggestions, onOpenLink: onOpenLink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct MarkdownEditorRepresentable: NSViewRepresentable {
    @Binding var text: String
    let linkSuggestions: @Sendable (String) async -> [LinkSuggestion]
    let onOpenLink: (String) -> Void

    func makeCoordinator() -> MarkdownEditorController {
        MarkdownEditorController()
    }

    func makeNSView(context: Context) -> MarkdownTextView {
        let controller = context.coordinator
        configure(controller)
        controller.setText(text)
        return controller.textView
    }

    func updateNSView(_ nsView: MarkdownTextView, context: Context) {
        let controller = context.coordinator
        configure(controller)
        controller.setText(text)
    }

    static func dismantleNSView(_ nsView: MarkdownTextView, coordinator: MarkdownEditorController) {
        coordinator.closeCompletion()
    }

    private func configure(_ controller: MarkdownEditorController) {
        let binding = $text
        controller.onTextChange = { newText in
            binding.wrappedValue = newText
        }
        controller.linkSuggestions = linkSuggestions
        controller.onOpenLink = onOpenLink
    }
}
