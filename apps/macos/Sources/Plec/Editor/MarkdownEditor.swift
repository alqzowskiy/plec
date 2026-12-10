import PlecCore
import SwiftUI

struct MarkdownEditor: View {
    @Binding private var text: String
    private let linkSuggestions: @Sendable (String) async -> [LinkSuggestion]
    private let onOpenLink: (String) -> Void
    private let imageBaseURL: URL?
    private let onImportImage: ((ImageImport) async -> String?)?
    private let focusRequest: Int
    private let placeholder: String?
    private let onLinkRelation: ((String, RelationType) -> Void)?

    init(
        text: Binding<String>,
        linkSuggestions: @escaping @Sendable (String) async -> [LinkSuggestion],
        onOpenLink: @escaping (String) -> Void,
        imageBaseURL: URL? = nil,
        onImportImage: ((ImageImport) async -> String?)? = nil,
        focusRequest: Int = 0,
        placeholder: String? = nil,
        onLinkRelation: ((String, RelationType) -> Void)? = nil
    ) {
        _text = text
        self.linkSuggestions = linkSuggestions
        self.onOpenLink = onOpenLink
        self.imageBaseURL = imageBaseURL
        self.onImportImage = onImportImage
        self.focusRequest = focusRequest
        self.placeholder = placeholder
        self.onLinkRelation = onLinkRelation
    }

    var body: some View {
        MarkdownEditorRepresentable(
            text: $text,
            linkSuggestions: linkSuggestions,
            onOpenLink: onOpenLink,
            imageBaseURL: imageBaseURL,
            onImportImage: onImportImage,
            focusRequest: focusRequest,
            placeholder: placeholder,
            onLinkRelation: onLinkRelation
        )
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct MarkdownEditorRepresentable: NSViewRepresentable {
    @Binding var text: String
    let linkSuggestions: @Sendable (String) async -> [LinkSuggestion]
    let onOpenLink: (String) -> Void
    let imageBaseURL: URL?
    let onImportImage: ((ImageImport) async -> String?)?
    let focusRequest: Int
    let placeholder: String?
    let onLinkRelation: ((String, RelationType) -> Void)?

    func makeCoordinator() -> MarkdownEditorController {
        MarkdownEditorController()
    }

    func makeNSView(context: Context) -> MarkdownTextView {
        let controller = context.coordinator
        configure(controller)
        controller.setText(text)
        controller.focusRequest = focusRequest
        return controller.textView
    }

    func updateNSView(_ nsView: MarkdownTextView, context: Context) {
        let controller = context.coordinator
        configure(controller)
        controller.setText(text)
        if controller.focusRequest != focusRequest {
            controller.focusRequest = focusRequest
            Task { @MainActor in
                nsView.window?.makeFirstResponder(nsView)
            }
        }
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
        controller.imageBaseURL = imageBaseURL
        controller.onImportImage = onImportImage
        controller.onLinkRelation = onLinkRelation
        if let placeholder, controller.textView.placeholder != placeholder {
            controller.textView.placeholder = placeholder
        }
    }
}
