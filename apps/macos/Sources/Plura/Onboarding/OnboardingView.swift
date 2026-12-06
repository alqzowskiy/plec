import PluraCore
import SwiftUI

enum OnboardingPage: Int, CaseIterable, Identifiable {
    case welcome
    case objects
    case links
    case boards
    case agents
    case shortcuts

    var id: Int {
        rawValue
    }

    var title: String {
        switch self {
        case .welcome: String(localized: "Welcome to Plura")
        case .objects: String(localized: "Four kinds of notes")
        case .links: String(localized: "Link as you write")
        case .boards: String(localized: "Lay it out on a board")
        case .agents: String(localized: "Let agents do the legwork")
        case .shortcuts: String(localized: "Move fast")
        }
    }

    var message: String {
        switch self {
        case .welcome:
            String(localized: "A workspace for your research. Everything you add is saved as plain files in a folder you own, so it also opens in Obsidian and syncs with any service you like.")
        case .objects:
            String(localized: "Papers are what you read. Concepts are terms in your own words. Ideas are your hypotheses. Directions are the areas everything is filed under.")
        case .links:
            String(localized: "Type two square brackets to link to any object. The other side shows the backlink on its own, and renaming never breaks a link.")
        case .boards:
            String(localized: "Drag objects from any list onto a board, group them into sections and connect them with arrows. Double-click empty space to add a note.")
        case .agents:
            String(localized: "Plura has no AI inside. Connect Claude, Codex, Gemini, Cursor or any other agent that speaks MCP and ask it to import papers, fill in fields or arrange a board. Its changes appear here right away. Your own notes stay yours.")
        case .shortcuts:
            String(localized: "A few keys cover most of the work. Everything is also in the menu bar.")
        }
    }
}

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var page: OnboardingPage
    private let onFinish: () -> Void

    init(startingAt page: OnboardingPage = .welcome, onFinish: @escaping () -> Void) {
        _page = State(initialValue: page)
        self.onFinish = onFinish
    }

    private var isLastPage: Bool {
        page == OnboardingPage.allCases.last
    }

    var body: some View {
        VStack(spacing: 0) {
            illustration
                .frame(height: 230)
                .frame(maxWidth: .infinity)
                .background(Color.primary.opacity(0.035))
            VStack(spacing: 10) {
                Text(page.title)
                    .font(.title.weight(.bold))
                Text(page.message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
                if page == .agents {
                    Button("Open Agent Settings…") {
                        openSettings()
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 26)
            .frame(height: 210, alignment: .top)
            footer
        }
        .frame(width: 600)
        .animation(Motion.gentle, value: page)
    }

    private var footer: some View {
        HStack {
            Button("Skip") {
                onFinish()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(isLastPage ? 0 : 1)
            .disabled(isLastPage)
            Spacer()
            HStack(spacing: 7) {
                ForEach(OnboardingPage.allCases) { candidate in
                    Circle()
                        .fill(candidate == page ? Color.accentColor : Color.primary.opacity(0.15))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityHidden(true)
            Spacer()
            HStack(spacing: 8) {
                if page != .welcome {
                    Button("Back") {
                        move(by: -1)
                    }
                }
                Button(isLastPage ? String(localized: "Start") : String(localized: "Next")) {
                    if isLastPage {
                        onFinish()
                    } else {
                        move(by: 1)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
    }

    private func move(by offset: Int) {
        if let next = OnboardingPage(rawValue: page.rawValue + offset) {
            page = next
        }
    }

    @ViewBuilder
    private var illustration: some View {
        switch page {
        case .welcome:
            VStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 104, height: 104)
                if !model.vaultPath.isEmpty {
                    Label(model.vaultPath, systemImage: "folder")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 40)
                }
            }
        case .objects:
            VStack(alignment: .leading, spacing: 10) {
                ForEach(ObjectType.displayOrder, id: \.self) { type in
                    HStack(spacing: 12) {
                        TypeGlyph(type: type, size: 30)
                        Text(type.pluralTitle)
                            .font(.title3.weight(.medium))
                    }
                }
            }
        case .links:
            LinkIllustration()
        case .boards:
            BoardIllustration()
        case .agents:
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    ForEach(AgentBrand.allCases) { brand in
                        AgentBrandTile(brand: brand)
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.arrow.down")
                        .foregroundStyle(.tertiary)
                    Text(verbatim: "MCP")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .tracking(0.6)
                }
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
            }
        case .shortcuts:
            VStack(alignment: .leading, spacing: 12) {
                ShortcutRow(keys: ["⌘", "K"], title: String(localized: "Jump to anything"))
                ShortcutRow(keys: ["⌘", "N"], title: String(localized: "New object"))
                ShortcutRow(keys: ["⇧", "⌘", "A"], title: String(localized: "Import from arXiv"))
                ShortcutRow(keys: ["⌘", "F"], title: String(localized: "Filter the list"))
            }
        }
    }
}

enum AgentBrand: String, CaseIterable, Identifiable {
    case claude
    case openai
    case googlegemini
    case cursor
    case githubcopilot
    case windsurf

    var id: String {
        rawValue
    }

    var imageName: String {
        "Agents/\(rawValue)"
    }

    var name: String {
        switch self {
        case .claude: "Claude"
        case .openai: "OpenAI Codex"
        case .googlegemini: "Gemini"
        case .cursor: "Cursor"
        case .githubcopilot: "GitHub Copilot"
        case .windsurf: "Windsurf"
        }
    }
}

struct AgentBrandTile: View {
    let brand: AgentBrand

    var body: some View {
        Image(brand.imageName)
            .resizable()
            .scaledToFit()
            .frame(width: 26, height: 26)
            .foregroundStyle(.primary.opacity(0.82))
            .frame(width: 54, height: 54)
            .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .help(Text(verbatim: brand.name))
            .accessibilityLabel(Text(verbatim: brand.name))
    }
}

struct ShortcutRow: View {
    let keys: [String]
    let title: String

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    Text(verbatim: key)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .frame(minWidth: 26, minHeight: 26)
                        .background(.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                        )
                }
            }
            .frame(width: 96, alignment: .trailing)
            Text(title)
                .font(.title3)
        }
    }
}

struct LinkIllustration: View {
    var body: some View {
        HStack(spacing: 16) {
            MiniCard(type: .paper, lines: 3) {
                HStack(spacing: 0) {
                    Text(verbatim: "… see ")
                        .foregroundStyle(.secondary)
                    Text(verbatim: "[[Mode Collapse]]")
                        .foregroundStyle(Color.accentColor)
                }
                .font(.system(size: 11))
            }
            Image(systemName: "arrow.right")
                .foregroundStyle(.tertiary)
            MiniCard(type: .concept, lines: 2) {
                Label(String(localized: "Linked from"), systemImage: "arrow.uturn.backward")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct MiniCard<Footer: View>: View {
    let type: ObjectType
    let lines: Int
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                TypeGlyph(type: type, size: 18)
                Capsule()
                    .fill(Color.primary.opacity(0.55))
                    .frame(width: 74, height: 6)
            }
            ForEach(0..<lines, id: \.self) { line in
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: line == lines - 1 ? 90 : 138, height: 5)
            }
            footer
        }
        .padding(12)
        .frame(width: 176, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
    }
}

struct BoardIllustration: View {
    var body: some View {
        HStack(alignment: .top, spacing: 26) {
            section(types: [.paper, .paper])
            section(types: [.idea])
            section(types: [.concept, .paper])
        }
        .overlay {
            HStack(spacing: 96) {
                Image(systemName: "arrow.right")
                Image(systemName: "arrow.right")
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
    }

    private func section(types: [ObjectType]) -> some View {
        VStack(spacing: 8) {
            ForEach(Array(types.enumerated()), id: \.offset) { _, type in
                HStack(spacing: 6) {
                    TypeGlyph(type: type, size: 16)
                    Capsule()
                        .fill(Color.primary.opacity(0.4))
                        .frame(width: 52, height: 5)
                }
                .padding(8)
                .frame(width: 100, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 120, height: 150)
        .background(
            Color.primary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cornerLarge, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }
}
