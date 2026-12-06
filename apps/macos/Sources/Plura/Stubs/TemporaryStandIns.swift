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
