import SwiftUI

enum Metrics {
    static let unit: CGFloat = 4
    static let cornerSmall: CGFloat = 6
    static let cornerMedium: CGFloat = 10
    static let cornerLarge: CGFloat = 14
    static let pageWidth: CGFloat = 720
    static let pagePadding: CGFloat = 40
    static let compactPagePadding: CGFloat = 28
    static let compactRowHeight: CGFloat = 30
    static let sidebarRowHeight: CGFloat = 28
}

enum Motion {
    static let quick: Animation = .spring(response: 0.2, dampingFraction: 0.9)
    static let gentle: Animation = .spring(response: 0.25, dampingFraction: 0.82)
}
