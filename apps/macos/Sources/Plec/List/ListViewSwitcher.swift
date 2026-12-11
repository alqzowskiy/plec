import PlecCore
import SwiftUI

struct ListViewSwitcher: View {
    let type: ObjectType
    @Environment(AppModel.self) private var model

    static var kanbanUnavailableReason: String {
        String(localized: "Kanban needs a field with choices, such as a status, to group cards by.")
    }

    var body: some View {
        let current = model.listViewMode(for: type)
        HStack(spacing: 2) {
            ForEach(ListViewMode.allCases) { mode in
                option(mode, isCurrent: mode == current, isAvailable: model.canShow(mode, for: type))
            }
        }
        .padding(2)
        .background(Palette.hover, in: RoundedRectangle(cornerRadius: Metrics.cornerSmall + 1, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "View"))
    }

    private func option(_ mode: ListViewMode, isCurrent: Bool, isAvailable: Bool) -> some View {
        Button {
            withAnimation(Motion.gentle) {
                model.showList(as: mode, for: type)
            }
        } label: {
            Image(systemName: mode.symbolName)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isCurrent ? Palette.textPrimary : Palette.textTertiary)
        .background(
            isCurrent ? Palette.selection : Color.clear,
            in: RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
        )
        .disabled(!isAvailable)
        .opacity(isAvailable ? 1 : 0.4)
        .accessibilityLabel(mode.title)
        .accessibilityHint(isAvailable ? "" : Self.kanbanUnavailableReason)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .help(mode.title)
        .overlay {
            if !isAvailable {
                Color.clear
                    .contentShape(Rectangle())
                    .help(Self.kanbanUnavailableReason)
                    .accessibilityHidden(true)
            }
        }
    }
}
