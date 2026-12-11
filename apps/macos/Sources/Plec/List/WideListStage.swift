import PlecCore
import SwiftUI

enum WideDetailPlacement: Equatable {
    case none
    case beside
    case alone
    case overlay
}

enum WideListLayout {
    static let minimumListWidth: CGFloat = 440
    static let maximumDetailWidth: CGFloat = 720

    static func stageWidth(windowWidth: CGFloat) -> CGFloat {
        windowWidth - AtlasMetrics.gap * 3 - AtlasMetrics.sidebarWidth
    }

    static func detailFits(windowWidth: CGFloat) -> Bool {
        stageWidth(windowWidth: windowWidth) >= minimumListWidth + AtlasMetrics.gap + AtlasMetrics.minimumDetailWidth
    }

    static func detailPlacement(windowWidth: CGFloat, showsDetail: Bool, isListCollapsed: Bool) -> WideDetailPlacement {
        guard showsDetail else {
            return .none
        }
        guard detailFits(windowWidth: windowWidth) else {
            return .overlay
        }
        return isListCollapsed ? .alone : .beside
    }

    static func detailWidth(windowWidth: CGFloat) -> CGFloat {
        let half = (stageWidth(windowWidth: windowWidth) - AtlasMetrics.gap) / 2
        return min(max(half, AtlasMetrics.minimumDetailWidth), maximumDetailWidth)
    }

    static func overlayWidth(windowWidth: CGFloat) -> CGFloat {
        min(AtlasMetrics.minimumDetailWidth, max(stageWidth(windowWidth: windowWidth) - AtlasMetrics.gap * 2, 320))
    }
}

struct WideListStage: View {
    let windowWidth: CGFloat
    @Environment(AppModel.self) private var model
    @AppStorage("atlas.listCollapsed") private var listIsCollapsed = false

    private var placement: WideDetailPlacement {
        WideListLayout.detailPlacement(
            windowWidth: windowWidth,
            showsDetail: model.selectedObjectID != nil,
            isListCollapsed: listIsCollapsed
        )
    }

    var body: some View {
        let placement = placement
        HStack(alignment: .top, spacing: AtlasMetrics.gap) {
            if placement != .alone {
                ContentColumn()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .atlasPanel(.glass)
            }
            if placement == .beside || placement == .alone {
                detail(placement)
                    .frame(width: placement == .beside ? WideListLayout.detailWidth(windowWidth: windowWidth) : nil)
                    .frame(maxWidth: placement == .alone ? .infinity : nil)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .overlay(alignment: .topTrailing) {
            if placement == .overlay {
                detail(placement)
                    .frame(width: WideListLayout.overlayWidth(windowWidth: windowWidth))
                    .frame(maxHeight: .infinity)
                    .padding(AtlasMetrics.gap)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(Motion.gentle, value: placement)
    }

    private func detail(_ placement: WideDetailPlacement) -> some View {
        DetailColumn()
            .atlasPanel(.reading)
            .environment(
                \.listToggle,
                ListToggle(isListVisible: placement == .beside) {
                    toggle(placement)
                }
            )
    }

    private func toggle(_ placement: WideDetailPlacement) {
        switch placement {
        case .beside:
            listIsCollapsed = true
        case .alone:
            listIsCollapsed = false
        case .overlay:
            model.selectedObjectID = nil
        case .none:
            break
        }
    }
}

struct WideListContent: View {
    let type: ObjectType
    let mode: ListViewMode
    let list: ObjectListModel

    var body: some View {
        Group {
            switch mode {
            case .table:
                ObjectTableView(type: type, items: list.visibleItems, allItems: list.items)
            case .kanban:
                KanbanBoardView(type: type, items: list.visibleItems)
            case .list:
                ObjectListView(items: list.visibleItems)
            }
        }
        .id(type)
    }
}
