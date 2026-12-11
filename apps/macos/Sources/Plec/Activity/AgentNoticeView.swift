import SwiftUI

extension AgentBrand {
    init?(actor: String) {
        let name = actor.lowercased()
        func mentions(_ words: String...) -> Bool {
            words.contains { name.contains($0) }
        }
        if mentions("claude") {
            self = .claude
        } else if mentions("codex", "openai", "chatgpt") {
            self = .openai
        } else if mentions("gemini") {
            self = .googlegemini
        } else if mentions("cursor") {
            self = .cursor
        } else if mentions("copilot", "visual studio code", "vs code", "vscode") {
            self = .githubcopilot
        } else if mentions("windsurf") {
            self = .windsurf
        } else {
            return nil
        }
    }
}

struct AgentMark: View {
    let actor: String

    var body: some View {
        Group {
            if let brand = AgentBrand(actor: actor) {
                Image(brand.imageName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
            } else {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .foregroundStyle(Palette.textSecondary)
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

struct AgentNoticeView: View {
    let notice: AgentNotice
    let onShow: () -> Void

    static let maximumWidth: CGFloat = 520

    var body: some View {
        AgentNoticeContent(notice: notice, onShow: onShow)
            .glassSurface(in: Capsule(), tint: Palette.sidebar.opacity(0.5))
            .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
    }
}

struct AgentNoticeContent: View {
    let notice: AgentNotice
    let onShow: () -> Void
    @State private var isShowHovered = false

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(actor: notice.actor)
            Text(verbatim: notice.message)
                .font(.system(size: 13))
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
            Button(action: onShow) {
                Text("Show")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Color.accentColor.opacity(isShowHovered ? 0.22 : 0.14), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .onHover { isShowHovered = $0 }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 36)
        .accessibilityElement(children: .contain)
    }
}

struct AgentNoticeHost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    static let bottomInset: CGFloat = 22
    static let bottomInsetOverGraphControls: CGFloat = 62

    var body: some View {
        let activity = model.agentActivity
        ZStack {
            if let notice = activity.notice {
                AgentNoticeView(notice: notice) {
                    activity.dismissNotice()
                    model.selection = .activity
                }
                .onHover { activity.setNoticeHovered($0) }
                .id(notice.id)
                .transition(reducesMotion ? .opacity : .opacity.combined(with: .offset(y: 10)))
            }
        }
        .frame(maxWidth: AgentNoticeView.maximumWidth)
        .animation(.easeInOut(duration: 0.3), value: activity.notice?.id)
        .onChange(of: activity.notice?.message) { _, message in
            if let message {
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }
}
