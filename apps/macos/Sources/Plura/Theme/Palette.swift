import AppKit
import SwiftUI

enum Palette {
    static let base = tone(light: 0xFFFFFF, dark: 0x17181B)
    static let sidebar = tone(light: 0xF2F2F4, dark: 0x101114)
    static let raised = tone(light: 0xFFFFFF, dark: 0x1E2024)
    static let sunken = tone(light: 0xF6F6F8, dark: 0x121316)
    static let hover = tone(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.045, darkAlpha: 0.055)
    static let selection = tone(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.1)
    static let line = tone(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.08)
    static let lineStrong = tone(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.16, darkAlpha: 0.15)
    static let textPrimary = tone(light: 0x1A1B1E, dark: 0xE7E8EB)
    static let textSecondary = tone(light: 0x5E616A, dark: 0xA2A5AD)
    static let textTertiary = tone(light: 0x9A9DA6, dark: 0x6C7079)

    private static func tone(
        light: UInt32,
        dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> Color {
        let lightColor = color(light, alpha: lightAlpha)
        let darkColor = color(dark, alpha: darkAlpha)
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
            }
        )
    }

    private static func color(_ value: UInt32, alpha: CGFloat) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .dark: String(localized: "Dark")
        case .light: String(localized: "Light")
        case .system: String(localized: "Match System")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .system: nil
        }
    }
}

enum AppearancePreference {
    static let key = "appearance.mode"

    static var stored: AppearanceMode {
        AppearanceMode(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .dark
    }

    static func apply(_ mode: AppearanceMode) {
        guard !AppEnvironment.isRunningTests else {
            return
        }
        NSApplication.shared.appearance = mode.appearance
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Palette.line)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

extension View {
    func panelSurface(cornerRadius: CGFloat = Metrics.cornerMedium) -> some View {
        background(Palette.raised, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Palette.line, lineWidth: 1)
            )
    }
}
