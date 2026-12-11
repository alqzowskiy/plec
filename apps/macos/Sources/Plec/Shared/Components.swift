import PlecCore
import SwiftUI

struct TypeGlyph: View {
    let type: ObjectType
    var size: CGFloat = 22
    @Environment(\.typeCatalog) private var catalog

    var body: some View {
        let appearance = catalog.appearance(of: type)
        SymbolGlyph(symbol: appearance.symbolName, tint: appearance.tint, size: size)
            .accessibilityLabel(appearance.singularTitle)
    }
}

struct SymbolGlyph: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                tint.opacity(0.14),
                in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            )
    }
}

struct Chip: View {
    let text: String
    var tint: Color = .secondary
    var isSelected = false

    var body: some View {
        Text(text)
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .foregroundStyle(isSelected ? tint : Color.secondary)
            .background(
                isSelected ? tint.opacity(0.18) : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
    }
}

struct ChoiceGlyph: View {
    let fieldName: String
    let value: String

    private var symbol: (name: String, color: Color) {
        switch (fieldName, value) {
        case ("stance", "supports"): ("arrow.up.right.circle.fill", Color("StanceSupports"))
        case ("stance", "contradicts"): ("arrow.down.right.circle.fill", Color("StanceContradicts"))
        case ("stance", "neutral"): ("minus.circle", .secondary)
        case ("stance", _): ("questionmark.circle", Color.secondary.opacity(0.6))
        case ("status", "to_read"), ("status", "raw"): ("circle.dashed", .secondary)
        case ("status", "reading"), ("status", "developing"):
            ("circle.lefthalf.filled", Color("TypeIdea"))
        case ("status", "read"), ("status", "tested"):
            ("checkmark.circle.fill", Color("StanceSupports"))
        case ("status", "dropped"): ("xmark.circle", Color.secondary.opacity(0.6))
        default: ("circle", .secondary)
        }
    }

    var body: some View {
        Image(systemName: symbol.name)
            .foregroundStyle(symbol.color)
            .imageScale(.medium)
            .accessibilityHidden(true)
    }
}

struct ChoiceLabel: View {
    let fieldName: String
    let value: String

    var body: some View {
        HStack(spacing: 5) {
            ChoiceGlyph(fieldName: fieldName, value: value)
            Text(DisplayText.choice(value))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            VStack(spacing: 5) {
                Text(title)
                    .font(.title3.weight(.semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
            HStack(spacing: 10) {
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                }
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                }
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, within: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var top = bounds.minY
        for row in arrange(subviews, within: bounds.width) {
            var leading = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: leading, y: top + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                leading += size.width + spacing
            }
            top += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, within availableWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let widthWithItem = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if widthWithItem > availableWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
                current.width = size.width
            } else {
                current.width = widthWithItem
            }
            current.indices.append(index)
            current.height = max(current.height, size.height)
        }
        if !current.indices.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

extension ObjectSummary {
    var dragPayload: ObjectDragPayload {
        ObjectDragPayload(
            id: id,
            path: path,
            title: title,
            objectType: objectType,
            preview: preview
        )
    }
}
