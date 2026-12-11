import SwiftUI

struct UnseenBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: count > 99 ? "99+" : String(count))
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 16)
            .background(Color.accentColor.opacity(0.16), in: Capsule())
            .accessibilityLabel(Text("Unseen changes: \(count)"))
    }
}
