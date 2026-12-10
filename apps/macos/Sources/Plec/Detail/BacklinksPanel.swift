import PlecCore
import SwiftUI

struct ReferenceRow: View {
    let type: ObjectType?
    let title: String
    let caption: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let type {
                    TypeGlyph(type: type, size: 20)
                } else {
                    Image(systemName: "questionmark.square.dashed")
                        .foregroundStyle(.tertiary)
                        .frame(width: 20, height: 20)
                }
                Text(title)
                    .lineLimit(1)
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                Color.primary.opacity(isHovered ? 0.06 : 0),
                in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

struct RelationPicker: View {
    let excludedID: String
    let onPick: (String, RelationType) -> Void
    @Environment(AppModel.self) private var model
    @State private var relationType: RelationType = .relatesTo
    @State private var query = ""
    @State private var results: [LinkSuggestion] = []
    @FocusState private var queryIsFocused: Bool

    private static let relationTypes: [RelationType] = [
        .relatesTo, .supports, .contradicts, .buildsOn, .partOf,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Relation", selection: $relationType) {
                ForEach(Self.relationTypes, id: \.self) { type in
                    Text(DisplayText.relation(type)).tag(type)
                }
            }
            .labelsHidden()
            TextField("", text: $query, prompt: Text("Find an object"))
                .textFieldStyle(.roundedBorder)
                .focused($queryIsFocused)
                .onSubmit {
                    if let first = results.first {
                        onPick(first.id, relationType)
                    }
                }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(results) { result in
                    ReferenceRow(type: result.objectType, title: result.title, caption: "") {
                        onPick(result.id, relationType)
                    }
                    .padding(.horizontal, 8)
                }
                if results.isEmpty {
                    Text("No matches")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 6)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .task(id: query) {
            let found = await model.linkSuggestions(for: query)
            results = found.filter { $0.id != excludedID }
        }
        .onAppear {
            queryIsFocused = true
        }
    }
}
