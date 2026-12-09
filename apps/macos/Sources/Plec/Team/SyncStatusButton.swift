import SwiftUI

extension SyncDisplayStatus.Tone {
    var color: Color {
        switch self {
        case .synced: Color(nsColor: .systemGreen)
        case .syncing: Color(nsColor: .systemBlue)
        case .quiet: Palette.textTertiary
        case .failed: Color(nsColor: .systemRed)
        }
    }
}

struct SyncStatusDot: View {
    let tone: SyncDisplayStatus.Tone
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct SyncStatusButton: View {
    let status: SyncDisplayStatus
    let problems: [String]
    let onSignIn: () -> Void
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 6) {
                SyncStatusDot(tone: status.tone)
                Text(status.shortTitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textSecondary)
                if case .syncing(let pending) = status {
                    Text(verbatim: String(pending))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(status.title)
        .accessibilityLabel(Text(status.title))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            SyncStatusDetails(status: status, problems: problems) {
                isPresented = false
                onSignIn()
            }
        }
    }
}

struct SyncStatusDetails: View {
    let status: SyncDisplayStatus
    let problems: [String]
    let onSignIn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SyncStatusDot(tone: status.tone, size: 8)
                Text(status.title)
                    .font(.headline)
            }
            Text(status.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !problems.isEmpty {
                Divider()
                Text("Not synced yet")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(Array(problems.suffix(3).enumerated()), id: \.offset) { _, problem in
                    Text(verbatim: problem)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if status.needsSignIn {
                HStack {
                    Spacer()
                    Button("Sign In…", action: onSignIn)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(width: 290, alignment: .leading)
    }
}
