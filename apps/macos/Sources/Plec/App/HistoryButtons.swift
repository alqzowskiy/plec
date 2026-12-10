import SwiftUI

struct HistoryButtons: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            HistoryButton(
                symbol: "chevron.left",
                title: String(localized: "Back"),
                isEnabled: model.canGoBack
            ) {
                model.goBack()
            }
            HistoryButton(
                symbol: "chevron.right",
                title: String(localized: "Forward"),
                isEnabled: model.canGoForward
            ) {
                model.goForward()
            }
        }
    }
}

private struct HistoryButton: View {
    let symbol: String
    let title: String
    let isEnabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 24)
                .background(
                    isHovered && isEnabled ? Palette.hover : .clear,
                    in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? Palette.textSecondary : Palette.textTertiary.opacity(0.5))
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}
