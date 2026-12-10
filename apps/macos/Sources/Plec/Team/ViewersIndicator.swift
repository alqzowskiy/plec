import SwiftUI

struct ViewerAvatars: View {
    static let shown = 3

    let viewers: [ObjectViewer]
    var size: CGFloat = 16

    var body: some View {
        if !viewers.isEmpty {
            HStack(spacing: 3) {
                HStack(spacing: -size * 0.3) {
                    ForEach(viewers.prefix(Self.shown)) { viewer in
                        MemberAvatar(
                            name: viewer.name,
                            color: MemberColor.color(hex: viewer.colorHex, userID: viewer.id),
                            size: size
                        )
                        .padding(1)
                        .background(Circle().fill(Palette.sunken))
                    }
                }
                if viewers.count > Self.shown {
                    Text(verbatim: "+\(viewers.count - Self.shown)")
                        .font(.system(size: size * 0.62, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textSecondary)
                }
                if viewers.contains(where: \.isEditing) {
                    Image(systemName: "pencil")
                        .font(.system(size: size * 0.62, weight: .semibold))
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            .help(ObjectViewer.summary(of: viewers))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: ObjectViewer.summary(of: viewers)))
        }
    }
}

struct ViewersLine: View {
    let viewers: [ObjectViewer]

    var body: some View {
        if !viewers.isEmpty {
            HStack(spacing: 6) {
                ViewerAvatars(viewers: viewers, size: 18)
                Text(verbatim: ObjectViewer.summary(of: viewers))
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
