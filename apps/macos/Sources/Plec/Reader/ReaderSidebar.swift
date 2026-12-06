import AppKit
import SwiftUI

struct ReaderSidebar: View {
    @Bindable var reader: ReaderModel

    var body: some View {
        VStack(spacing: 0) {
            Picker(ReaderStrings.Sidebar.content, selection: $reader.sidebarMode) {
                ForEach(ReaderModel.SidebarMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol)
                        .labelStyle(.iconOnly)
                        .help(mode.title)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)
            Group {
                switch reader.sidebarMode {
                case .thumbnails:
                    ReaderThumbnailsRepresentable(pdfView: reader.pdfView)
                case .outline:
                    ReaderOutlineList(reader: reader)
                case .highlights:
                    ReaderHighlightList(reader: reader)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ReaderOutlineList: View {
    let reader: ReaderModel

    var body: some View {
        if reader.outline.isEmpty {
            ReaderSidebarMessage(symbol: "list.bullet.indent", title: ReaderStrings.Sidebar.noOutline, message: nil)
        } else {
            List {
                OutlineGroup(reader.outline, children: \.children) { item in
                    Button {
                        reader.reveal(item)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.title)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            if let pageIndex = item.pageIndex {
                                Text(String(pageIndex + 1))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.sidebar)
        }
    }
}

struct ReaderHighlightList: View {
    @Bindable var reader: ReaderModel

    var body: some View {
        if reader.highlights.isEmpty {
            ReaderSidebarMessage(
                symbol: "highlighter",
                title: ReaderStrings.Sidebar.noHighlightsTitle,
                message: reader.canAnnotate && reader.hasTextLayer ? ReaderStrings.Sidebar.noHighlightsMessage : nil
            )
        } else {
            List(selection: $reader.selectedHighlightID) {
                ForEach(reader.highlights) { highlight in
                    ReaderHighlightRow(highlight: highlight)
                        .tag(highlight.id)
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                reader.reveal(highlight)
                            }
                        )
                        .contextMenu {
                            menu(for: highlight)
                        }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: reader.selectedHighlightID) { _, selected in
                if let highlight = reader.highlights.first(where: { $0.id == selected }) {
                    reader.reveal(highlight)
                }
            }
            .onDeleteCommand {
                if let highlight = reader.selectedHighlight {
                    reader.remove(highlight)
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for highlight: ReaderHighlight) -> some View {
        if reader.canCopy, !highlight.text.isEmpty {
            Button(ReaderStrings.Toolbar.addToNote) {
                Task {
                    await reader.addToNote(highlight)
                }
            }
            Button(ReaderStrings.Menu.copyText) {
                reader.copyText(of: highlight)
            }
        }
        if reader.canAnnotate {
            Divider()
            Picker(
                ReaderStrings.Menu.highlightColor,
                selection: Binding(
                    get: { HighlightColor.nearest(to: highlight.color) ?? reader.highlightColor },
                    set: { reader.recolor(highlight, to: $0) }
                )
            ) {
                ForEach(HighlightColor.allCases) { color in
                    Label {
                        Text(color.title)
                    } icon: {
                        Image(nsImage: color.swatch)
                    }
                    .tag(color)
                }
            }
            Divider()
            Button(ReaderStrings.Menu.removeHighlight, role: .destructive) {
                reader.remove(highlight)
            }
        }
    }
}

struct ReaderHighlightRow: View {
    let highlight: ReaderHighlight

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Color(nsColor: highlight.color))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(highlight.text.isEmpty ? ReaderStrings.Sidebar.highlightWithoutText : highlight.text)
                    .font(.callout)
                    .foregroundStyle(highlight.text.isEmpty ? .secondary : .primary)
                    .lineLimit(4)
                Text(ReaderStrings.Sidebar.page(highlight.pageIndex + 1))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            ReaderStrings.Sidebar.highlightLabel(page: highlight.pageIndex + 1, text: highlight.text)
        )
    }
}

struct ReaderSidebarMessage: View {
    let symbol: String
    let title: String
    let message: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
