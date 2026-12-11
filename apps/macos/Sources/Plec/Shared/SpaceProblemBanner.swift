import SwiftUI

struct SpaceProblemBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.spaceProblems.isEmpty {
            SpaceProblemNotice(problems: model.spaceProblems) {
                Task {
                    await model.reloadSpace()
                }
            }
        }
    }
}

struct SpaceProblemNotice: View {
    let problems: [String]
    let onReload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("space.yaml has a problem")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.textPrimary)
                    Text("Until it is fixed, the space keeps the tabs it had before. Plec does not change the file.")
                        .font(.callout)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                    Text(verbatim: problem)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Palette.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 24)
            HStack {
                Spacer(minLength: 0)
                Button("Reload", action: onReload)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.orange.opacity(0.1),
            in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.25), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }
}
