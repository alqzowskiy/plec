import PluraCore
import SwiftUI

struct MarkdownEditor: View {
    @Binding var text: String
    let linkSuggestions: @Sendable (String) async -> [LinkSuggestion]
    let onOpenLink: (String) -> Void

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
        TextEditor(text: $text)
            .font(.system(size: 15))
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
    }
}

struct BoardCanvas: View {
    let document: BoardDocument
    let onCommit: ([BoardNode], [BoardEdge]) -> Void
    let onOpenObject: (String) -> Void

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
        Text(verbatim: "\(document.name): \(document.nodes.count)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
