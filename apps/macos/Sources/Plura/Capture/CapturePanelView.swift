import PluraCore
import SwiftUI

enum CaptureStyle {
    static let tint = Color(nsColor: .windowBackgroundColor).opacity(0.4)
    static let border = Color.primary.opacity(0.1)
    static let secondaryText = Color.primary.opacity(0.62)
    static let quietText = Color.primary.opacity(0.4)
    static let placeholder = Color.primary.opacity(0.34)
}

struct CapturePanelView: View {
    let model: CapturePanelModel

    private static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    var body: some View {
        Group {
            if model.needsSpace {
                NeedsSpaceContent(model: model)
            } else {
                CaptureComposer(model: model)
            }
        }
        .frame(width: CapturePlacement.width)
        .background {
            ZStack {
                Color.clear.glassSurface(in: Self.shape, over: .desktop)
                Self.shape.fill(CaptureStyle.tint)
            }
        }
        .overlay(Self.shape.strokeBorder(CaptureStyle.border, lineWidth: 1))
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            model.updateContentSize(size)
        }
    }
}

private struct CaptureComposer: View {
    let model: CapturePanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                CaptureTextEditor(
                    text: Binding(get: { model.text }, set: { model.edit($0) }),
                    isEditable: !model.isSaving,
                    model: model
                )
                if model.text.isEmpty {
                    Text(CaptureStrings.Panel.placeholder)
                        .font(.system(size: CaptureTextView.fontSize))
                        .foregroundStyle(CaptureStyle.placeholder)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            CaptureStatusLine(model: model)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }
}

private struct CaptureStatusLine: View {
    let model: CapturePanelModel

    private var tagsText: String? {
        let tags = model.intent?.userTags ?? []
        return tags.isEmpty ? nil : tags.map { "#\($0)" }.joined(separator: " ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let failure = model.failure {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text(failure)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.statusPrefix)
            }
            SpaceButton(model: model)
            if model.failure == nil, let tagsText {
                Text(tagsText)
                    .foregroundStyle(CaptureStyle.quietText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if model.isSaving {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 14, height: 14)
            } else if model.intent != nil {
                Image(systemName: "return")
                    .foregroundStyle(CaptureStyle.quietText)
                    .help(CaptureStrings.Panel.saveHelp)
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(CaptureStyle.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SpaceButton: View {
    let model: CapturePanelModel

    var body: some View {
        let name = model.target?.name ?? "\u{2013}"
        if model.entries.count > 1 {
            Menu {
                ForEach(model.entries) { entry in
                    Button {
                        model.choose(entry.space)
                    } label: {
                        if entry.isChecked {
                            Label(entry.space.name, systemImage: "checkmark")
                        } else {
                            Text(verbatim: entry.space.name)
                        }
                    }
                    .disabled(!entry.isEnabled)
                }
            } label: {
                Text(verbatim: name)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.primary.opacity(0.85))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .disabled(model.isSaving)
            .accessibilityLabel(CaptureStrings.Panel.chooseSpace)
        } else {
            Text(verbatim: name)
                .fontWeight(.medium)
                .foregroundStyle(Color.primary.opacity(0.85))
        }
    }
}

private struct NeedsSpaceContent: View {
    let model: CapturePanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(CaptureStyle.secondaryText)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(CaptureStrings.Panel.needsSpaceTitle)
                        .font(.system(size: 16, weight: .semibold))
                    Text(CaptureStrings.Panel.needsSpaceMessage)
                        .font(.callout)
                        .foregroundStyle(CaptureStyle.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(CaptureStrings.Panel.openPlura) {
                    model.openApp()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
    }
}
