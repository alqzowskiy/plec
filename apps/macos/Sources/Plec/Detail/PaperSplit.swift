import SwiftUI

nonisolated enum PaperSplitLayout {
    static let defaultFraction = 0.56
    static let smallestLeading: CGFloat = 300
    static let smallestTrailing: CGFloat = 320
    static let dividerWidth: CGFloat = 1

    static func trailingWidth(total: CGFloat, fraction: Double) -> CGFloat {
        let available = max(total - dividerWidth, 0)
        guard available >= smallestLeading + smallestTrailing else {
            let share = smallestTrailing / (smallestLeading + smallestTrailing)
            return (available * share).rounded()
        }
        let wanted = (available * CGFloat(fraction.isFinite ? fraction : defaultFraction)).rounded()
        return min(max(wanted, smallestTrailing), available - smallestLeading)
    }

    static func fraction(total: CGFloat, trailingWidth width: CGFloat) -> Double {
        let available = max(total - dividerWidth, 1)
        let clamped = Self.trailingWidth(total: total, fraction: Double(width / available))
        return Double(clamped / available)
    }
}

struct PaperSplit<Leading: View, Trailing: View>: View {
    @Binding var trailingFraction: Double
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @State private var widthAtDragStart: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let total = proxy.size.width
            let trailingWidth = PaperSplitLayout.trailingWidth(total: total, fraction: trailingFraction)
            HStack(spacing: 0) {
                leading
                    .frame(width: max(total - trailingWidth - PaperSplitLayout.dividerWidth, 0))
                divider(total: total, trailingWidth: trailingWidth)
                trailing
                    .frame(width: trailingWidth)
            }
        }
    }

    private func divider(total: CGFloat, trailingWidth: CGFloat) -> some View {
        Rectangle()
            .fill(Palette.line)
            .frame(width: PaperSplitLayout.dividerWidth)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = widthAtDragStart ?? trailingWidth
                                widthAtDragStart = start
                                trailingFraction = PaperSplitLayout.fraction(
                                    total: total,
                                    trailingWidth: start - drag.translation.width
                                )
                            }
                            .onEnded { _ in
                                widthAtDragStart = nil
                            }
                    )
            }
            .accessibilityHidden(true)
    }
}
