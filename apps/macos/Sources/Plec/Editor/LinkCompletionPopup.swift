import AppKit
import Observation
import PlecCore
import SwiftUI

@Observable
final class LinkCompletionModel {
    var items: [LinkSuggestion] = []
    var selectedIndex = 0
    var hasResults = false
    var offersRelations = false
    var relation: RelationType?

    static let relationChoices: [RelationType?] = [nil, .supports, .contradicts, .buildsOn, .partOf, .relatesTo]

    var selectedSuggestion: LinkSuggestion? {
        items.indices.contains(selectedIndex) ? items[selectedIndex] : nil
    }

    func cycleRelation(by delta: Int) {
        let choices = Self.relationChoices
        let index = choices.firstIndex(of: relation) ?? 0
        relation = choices[(index + delta + choices.count) % choices.count]
    }

    static func title(of relation: RelationType?) -> String {
        guard let relation else {
            return String(localized: "Mention", table: "Editor")
        }
        return DisplayText.relation(relation)
    }
}

final class LinkCompletionPopup {
    static let width: CGFloat = 320
    static let rowHeight: CGFloat = Metrics.compactRowHeight
    static let padding: CGFloat = 5
    static let maximumVisibleRows = 8
    static let footerHeight: CGFloat = 28

    let model = LinkCompletionModel()
    var onPick: ((LinkSuggestion) -> Void)?

    private var panel: LinkCompletionPanel?
    private var anchorRect: CGRect = .zero
    private(set) var anchor: Int?

    var isOpen: Bool { panel?.isVisible == true }

    var selectedSuggestion: LinkSuggestion? { model.selectedSuggestion }

    func show(anchor: Int, anchorRect: CGRect, parent: NSWindow) {
        let isNewAnchor = self.anchor != anchor
        self.anchor = anchor
        self.anchorRect = anchorRect
        if isNewAnchor {
            model.items = []
            model.selectedIndex = 0
            model.hasResults = false
            model.relation = nil
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.appearance = parent.effectiveAppearance
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
        }
        layout()
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFront(nil)
            guard !AppEnvironment.isRunningTests else {
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    func reposition(anchorRect: CGRect) {
        self.anchorRect = anchorRect
        layout()
    }

    func setResults(_ results: [LinkSuggestion]) {
        let previous = model.selectedSuggestion?.id
        model.items = results
        model.hasResults = true
        if let previous, let index = results.firstIndex(where: { $0.id == previous }) {
            model.selectedIndex = index
        } else {
            model.selectedIndex = 0
        }
        layout()
    }

    func moveSelection(by delta: Int) {
        guard !model.items.isEmpty else { return }
        let count = model.items.count
        model.selectedIndex = (model.selectedIndex + delta + count) % count
    }

    func close() {
        anchor = nil
        guard let panel, panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private var contentHeight: CGFloat {
        let rows = max(1, min(model.items.count, Self.maximumVisibleRows))
        let footer = model.offersRelations ? Self.footerHeight : 0
        return CGFloat(rows) * Self.rowHeight + Self.padding * 2 + footer
    }

    private func layout() {
        guard let panel else { return }
        let size = CGSize(width: Self.width, height: contentHeight)
        let gap: CGFloat = 6
        var origin = CGPoint(x: anchorRect.minX - Self.padding - 8, y: anchorRect.minY - gap - size.height)
        if let screen = panel.parent?.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if origin.y < visible.minY {
                origin.y = anchorRect.maxY + gap
            }
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        }
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    private func makePanel() -> LinkCompletionPanel {
        let panel = LinkCompletionPanel()
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: Metrics.cornerMedium)
        let hosting = FirstMouseHostingView(
            rootView: LinkSuggestionList(model: model) { [weak self] suggestion in
                self?.onPick?(suggestion)
            }
        )
        hosting.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = effect
        return panel
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { @Sendable rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

final class LinkCompletionPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class FirstMouseHostingView: NSHostingView<LinkSuggestionList> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct LinkSuggestionList: View {
    let model: LinkCompletionModel
    let onPick: (LinkSuggestion) -> Void

    var body: some View {
        VStack(spacing: 0) {
            suggestions
            if model.offersRelations {
                relationFooter
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.cornerMedium, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    private var relationFooter: some View {
        HStack(spacing: 6) {
            Text("Link as", tableName: "Editor")
                .foregroundStyle(.secondary)
            Button {
                model.cycleRelation(by: 1)
            } label: {
                Text(LinkCompletionModel.title(of: model.relation))
                    .foregroundStyle(model.relation == nil ? Color.primary : Color.accentColor)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 6)
            Text("Tab changes it", tableName: "Editor")
                .foregroundStyle(.tertiary)
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 13)
        .frame(height: LinkCompletionPopup.footerHeight)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private var suggestions: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    if model.items.isEmpty {
                        Text(model.hasResults ? String(localized: "No matches", table: "Editor") : "")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: LinkCompletionPopup.rowHeight, alignment: .leading)
                            .padding(.horizontal, 10)
                    }
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, suggestion in
                        LinkSuggestionRow(suggestion: suggestion, isSelected: index == model.selectedIndex)
                            .id(suggestion.id)
                            .contentShape(Rectangle())
                            .onTapGesture { onPick(suggestion) }
                    }
                }
                .padding(LinkCompletionPopup.padding)
            }
            .scrollIndicators(.automatic)
            .onChange(of: model.selectedIndex) { _, index in
                guard model.items.indices.contains(index) else { return }
                proxy.scrollTo(model.items[index].id)
            }
        }
    }
}

struct LinkSuggestionRow: View {
    let suggestion: LinkSuggestion
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: suggestion.shownAppearance.symbolName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(suggestion.shownAppearance.tint)
                .frame(width: 18)
            Text(suggestion.title)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if suggestion.linkTarget != suggestion.title {
                Text(suggestion.linkTarget)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: LinkCompletionPopup.rowHeight)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous)
                    .fill(Color.accentColor.opacity(0.18))
            }
        }
        .animation(Motion.quick, value: isSelected)
    }
}
