import PluraCore
import SwiftUI

enum AtlasMetrics {
    static let gap: CGFloat = 10
    static let sidebarWidth: CGFloat = 236
    static let listWidth: CGFloat = 348
    static let homePanelWidth: CGFloat = 304
    static let panelRadius: CGFloat = 18
    static let titleBarInset: CGFloat = 38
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

    private var leadingInset: CGFloat {
        let sidebar = AtlasMetrics.gap * 2 + AtlasMetrics.sidebarWidth
        return showsList ? sidebar + AtlasMetrics.listWidth + AtlasMetrics.gap : sidebar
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
            .padding(AtlasMetrics.gap)
            .animation(Motion.gentle, value: model.selection)
            .animation(Motion.gentle, value: showsDetail)
            if isHome {
                HomeHeader()
                    .padding(.leading, homeInset + 14)
                    .padding(.top, AtlasMetrics.gap + 12)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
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
        } else {
            ContentColumn()
                .frame(width: AtlasMetrics.listWidth)
                .atlasPanel(.glass)
                .transition(Self.arrival)
            if showsDetail {
                DetailColumn()
                    .atlasPanel(.reading)
                    .transition(Self.arrival)
            } else {
                Spacer(minLength: 0)
                    .allowsHitTesting(false)
            }
        }
    }

    private static var arrival: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 14)).combined(with: .scale(scale: 0.985)),
            removal: .opacity
        )
    }
}
