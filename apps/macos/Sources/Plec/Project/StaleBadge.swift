import PlecCore
import SwiftUI

struct StaleBadge: View {
    let staleness: NoteStaleness

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 9, weight: .semibold))
            Text("Stale")
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(Color.orange)
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(Color.orange.opacity(0.14), in: Capsule())
        .fixedSize()
        .help(ProjectMemoryDisplay.badgeHelp(staleness))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Stale note"))
        .accessibilityHint(Text(ProjectMemoryDisplay.badgeHelp(staleness)))
    }
}
