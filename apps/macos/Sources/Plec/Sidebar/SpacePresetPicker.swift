import PlecCore
import SwiftUI

nonisolated enum SpacePresetText {
    static let all: [SpacePreset] = [.research, .project, .blank]

    static func title(_ preset: SpacePreset) -> String {
        switch preset {
        case .research: String(localized: "Research")
        case .project: String(localized: "Project")
        case .blank: String(localized: "Blank")
        }
    }

    static func summary(_ preset: SpacePreset) -> String {
        switch preset {
        case .research: String(localized: "Papers, concepts, ideas and directions for reading and thinking.")
        case .project: String(localized: "Memory about a code project that your agents keep current.")
        case .blank: String(localized: "One tab of notes. Add your own tabs later in Settings.")
        }
    }

    static func symbol(_ preset: SpacePreset) -> String {
        switch preset {
        case .research: "books.vertical"
        case .project: "chevron.left.forwardslash.chevron.right"
        case .blank: "square.dashed"
        }
    }

    static func tabs(of preset: SpacePreset, language: Language = systemLanguage()) -> [TypeAppearance] {
        TypeCatalog(definitions: presetSpaceDescription(preset: preset, language: language).types).visibleAppearances
    }
}

@MainActor
enum ProjectFolderPicker {
    static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Use This Folder")
        panel.message = String(localized: "Choose the folder with the project’s code.")
        guard panel.runModal() == .OK, let folder = panel.url else {
            return nil
        }
        return folder.path(percentEncoded: false)
    }
}

struct SpacePresetPicker: View {
    @Binding var preset: SpacePreset

    var body: some View {
        HStack(spacing: 8) {
            ForEach(SpacePresetText.all, id: \.self) { candidate in
                SpacePresetCard(preset: candidate, isSelected: candidate == preset) {
                    preset = candidate
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SpacePresetCard: View {
    let preset: SpacePreset
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: SpacePresetText.symbol(preset))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Palette.textSecondary)
                    .frame(height: 18)
                Text(SpacePresetText.title(preset))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text(SpacePresetText.summary(preset))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .topLeading)
            .background(
                isSelected ? Color.accentColor.opacity(0.1) : (isHovered ? Palette.hover : Palette.raised),
                in: RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : Palette.line, lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct PresetTabsPreview: View {
    let preset: SpacePreset

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(SpacePresetText.tabs(of: preset), id: \.type) { tab in
                HStack(spacing: 5) {
                    Image(systemName: tab.symbolName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tab.tint)
                    Text(tab.pluralTitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.textSecondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Palette.hover, in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Tabs in this space"))
    }
}

struct ProjectFolderRow: View {
    @Binding var projectRoot: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                if let projectRoot {
                    Text(verbatim: projectRoot)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(Palette.textPrimary)
                        .help(projectRoot)
                } else {
                    Text("No code folder yet")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if projectRoot != nil {
                    Button("Clear") {
                        projectRoot = nil
                    }
                }
                Button(projectRoot == nil ? String(localized: "Choose Code Folder…") : String(localized: "Change…")) {
                    if let folder = ProjectFolderPicker.chooseFolder() {
                        projectRoot = folder
                    }
                }
            }
            .controlSize(.small)
            Text("Agents read this folder to keep the notes about it current. You can skip it and set it later in Settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
