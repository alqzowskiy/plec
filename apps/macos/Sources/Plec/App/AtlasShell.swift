import PlecCore
import SwiftUI

enum AtlasMetrics {
    static let gap: CGFloat = 10
    static let sidebarWidth: CGFloat = 236
    static let listWidth: CGFloat = 348
    static let homePanelWidth: CGFloat = 304
    static let panelRadius: CGFloat = 18
    static let titleBarInset: CGFloat = 38
    static let minimumDetailWidth: CGFloat = 560
}

enum AtlasListPlacement: Equatable {
    case column
    case hidden
    case drawer
}

enum AtlasLayout {
    static func listFits(windowWidth: CGFloat) -> Bool {
        let needed = AtlasMetrics.gap * 4 + AtlasMetrics.sidebarWidth + AtlasMetrics.listWidth
            + AtlasMetrics.minimumDetailWidth
        return windowWidth >= needed
    }

    static func listPlacement(
        windowWidth: CGFloat,
        showsDetail: Bool,
        isCollapsed: Bool,
        isDrawerOpen: Bool
    ) -> AtlasListPlacement {
        guard showsDetail else {
            return .column
        }
        if listFits(windowWidth: windowWidth) {
            return isCollapsed ? .hidden : .column
        }
        return isDrawerOpen ? .drawer : .hidden
    }
}

nonisolated struct ListToggle: Sendable {
    let isListVisible: Bool
    let toggle: @MainActor @Sendable () -> Void
}

extension EnvironmentValues {
    @Entry var listToggle: ListToggle? = nil
}

enum AtlasPanelStyle {
    case glass
    case reading
    case solid
}

extension View {
    func atlasPanel(_ style: AtlasPanelStyle = .glass) -> some View {
        modifier(AtlasPanelModifier(style: style))
    }
}

struct AtlasPanelModifier: ViewModifier {
    let style: AtlasPanelStyle

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius, style: .continuous)
    }

    private var tint: Color {
        switch style {
        case .glass: Palette.sidebar.opacity(0.5)
        case .reading: Palette.base.opacity(0.8)
        case .solid: Palette.sunken
        }
    }

    func body(content: Content) -> some View {
        Group {
            if style == .solid {
                content
                    .background(Palette.sunken)
                    .clipShape(shape)
            } else {
                content
                    .clipShape(shape)
                    .glassSurface(in: shape, tint: tint)
            }
        }
        .overlay(shape.strokeBorder(Palette.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 24, y: 10)
    }
}

struct AtlasShell: View {
    @Environment(AppModel.self) private var model
    @AppStorage("atlas.listCollapsed") private var listIsCollapsed = false
    @State private var isListDrawerOpen = false
    @State private var windowWidth: CGFloat = 1360
    @State private var list = ObjectListModel()

    private var isHome: Bool {
        model.selection == .home || model.selection == nil
    }

    private var showsDetail: Bool {
        model.selectedObjectID != nil && model.selection != .trash
    }

    private var showsList: Bool {
        switch model.selection {
        case .objects, .tag, .trash: true
        case .home, .board, .activity, .none: false
        }
    }

    private var listPlacement: AtlasListPlacement {
        AtlasLayout.listPlacement(
            windowWidth: windowWidth,
            showsDetail: showsDetail,
            isCollapsed: listIsCollapsed,
            isDrawerOpen: isListDrawerOpen
        )
    }

    private var leadingInset: CGFloat {
        let sidebar = AtlasMetrics.gap * 2 + AtlasMetrics.sidebarWidth
        let showsListColumn = showsList && listPlacement == .column
        return showsListColumn ? sidebar + AtlasMetrics.listWidth + AtlasMetrics.gap : sidebar
    }

    private func toggleList() {
        switch listPlacement {
        case .column:
            listIsCollapsed = true
        case .drawer:
            isListDrawerOpen = false
        case .hidden:
            if AtlasLayout.listFits(windowWidth: windowWidth) {
                listIsCollapsed = false
            } else {
                isListDrawerOpen = true
            }
        }
    }

    private var homeInset: CGFloat {
        AtlasMetrics.gap * 2 + AtlasMetrics.sidebarWidth
    }

    private var trailingInset: CGFloat {
        isHome ? AtlasMetrics.gap * 2 + AtlasMetrics.homePanelWidth : 0
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Palette.sunken
            TrafficLightInset()
                .frame(width: 0, height: 0)
            GraphAtlas(
                isExploring: isHome,
                focusID: model.selectedObjectID,
                leadingInset: leadingInset,
                trailingInset: trailingInset
            ) { objectID in
                Task {
                    await model.open(objectID: objectID)
                }
            }
            HStack(alignment: .top, spacing: AtlasMetrics.gap) {
                SidebarView()
                    .frame(width: AtlasMetrics.sidebarWidth)
                    .atlasPanel(.glass)
                stage
            }
            .environment(list)
            .padding(AtlasMetrics.gap)
            .animation(Motion.gentle, value: model.selection)
            .animation(Motion.gentle, value: showsDetail)
            .animation(Motion.gentle, value: listPlacement)
            if isHome {
                HomeHeader()
                    .padding(.leading, homeInset + 14)
                    .padding(.top, AtlasMetrics.gap + 12)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            AgentNoticeHost()
                .padding(.leading, homeInset)
                .padding(.trailing, trailingInset)
                .padding(
                    .bottom,
                    isHome ? AgentNoticeHost.bottomInsetOverGraphControls : AgentNoticeHost.bottomInset
                )
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            windowWidth = width
        }
        .onChange(of: model.selectedObjectID) {
            isListDrawerOpen = false
        }
        .navigationTitle(model.currentSpaceName)
    }

    @ViewBuilder
    private var stage: some View {
        if case .board(let path) = model.selection, let client = model.client {
            BoardScreen(path: path, client: client)
                .id(path)
                .atlasPanel(.solid)
                .transition(Self.arrival)
        } else if model.selection == .activity {
            ActivityScreen()
                .atlasPanel(.reading)
                .transition(Self.arrival)
        } else if isHome {
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            HomePanel()
                .frame(width: AtlasMetrics.homePanelWidth)
                .atlasPanel(.glass)
                .transition(Self.arrival)
        } else if model.wideListMode != nil {
            WideListStage(windowWidth: windowWidth)
                .transition(Self.arrival)
        } else {
            if listPlacement == .column {
                ContentColumn()
                    .frame(width: AtlasMetrics.listWidth)
                    .atlasPanel(.glass)
                    .transition(Self.arrival)
            }
            DetailColumn()
                .atlasPanel(.reading)
                .overlay(alignment: .topLeading) {
                    if listPlacement == .drawer {
                        ContentColumn()
                            .frame(width: AtlasMetrics.listWidth)
                            .atlasPanel(.glass)
                            .padding(AtlasMetrics.gap)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                }
                .environment(
                    \.listToggle,
                    ListToggle(isListVisible: listPlacement != .hidden) {
                        toggleList()
                    }
                )
                .transition(Self.arrival)
        }
    }

    private static var arrival: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 14)).combined(with: .scale(scale: 0.985)),
            removal: .opacity
        )
    }
}
