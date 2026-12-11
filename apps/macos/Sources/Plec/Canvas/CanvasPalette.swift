import AppKit
import PlecCore
import SwiftUI

struct CanvasPalette {
    let isDark: Bool
    let background: CGColor
    let gridDot: CGColor
    let cardFill: CGColor
    let cardBorder: CGColor
    let shadowNear: CGColor
    let shadowFar: CGColor
    let primaryText: NSColor
    let secondaryText: NSColor
    let tertiaryText: NSColor
    let skeleton: CGColor
    let sectionFill: CGColor
    let sectionBorder: CGColor
    let sectionLabel: NSColor
    let edge: CGColor
    let accent: CGColor
    let accentFill: CGColor
    let accentNSColor: NSColor
    let labelPill: CGColor
    private let objectTints: [ObjectType: NSColor]
    let catalog: TypeCatalog
    private let presetTints: [CanvasColorChoice: NSColor]
    let appearance: NSAppearance

    static func resolve(for appearance: NSAppearance, catalog: TypeCatalog = .research) -> CanvasPalette {
        var palette: CanvasPalette?
        appearance.performAsCurrentDrawingAppearance {
            palette = CanvasPalette(resolvingIn: appearance, catalog: catalog)
        }
        return palette ?? CanvasPalette(resolvingIn: appearance, catalog: catalog)
    }

    private init(resolvingIn appearance: NSAppearance, catalog: TypeCatalog) {
        self.catalog = catalog
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        func resolved(_ color: NSColor) -> NSColor {
            NSColor(cgColor: color.cgColor) ?? color
        }
        let black = NSColor.black
        let white = NSColor.white
        self.appearance = appearance
        isDark = dark
        background = dark
            ? CGColor(srgbRed: 0.071, green: 0.075, blue: 0.086, alpha: 1)
            : CGColor(srgbRed: 0.965, green: 0.965, blue: 0.973, alpha: 1)
        gridDot = (dark ? white.withAlphaComponent(0.075) : black.withAlphaComponent(0.1)).cgColor
        cardFill = dark
            ? CGColor(srgbRed: 0.118, green: 0.125, blue: 0.141, alpha: 1)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        cardBorder = (dark ? white.withAlphaComponent(0.11) : black.withAlphaComponent(0.085)).cgColor
        shadowNear = black.withAlphaComponent(dark ? 0.32 : 0.05).cgColor
        shadowFar = black.withAlphaComponent(dark ? 0.28 : 0.06).cgColor
        primaryText = resolved(.labelColor)
        secondaryText = resolved(.secondaryLabelColor)
        tertiaryText = resolved(.tertiaryLabelColor)
        skeleton = (dark ? white.withAlphaComponent(0.16) : black.withAlphaComponent(0.12)).cgColor
        sectionFill = (dark ? white.withAlphaComponent(0.03) : black.withAlphaComponent(0.025)).cgColor
        sectionBorder = (dark ? white.withAlphaComponent(0.08) : black.withAlphaComponent(0.07)).cgColor
        sectionLabel = resolved(.secondaryLabelColor)
        edge = (dark ? white.withAlphaComponent(0.36) : black.withAlphaComponent(0.34)).cgColor
        let accentColor = resolved(.controlAccentColor)
        accentNSColor = accentColor
        accent = accentColor.cgColor
        accentFill = accentColor.withAlphaComponent(0.08).cgColor
        labelPill = cardFill
        var tints: [ObjectType: NSColor] = [:]
        for type in catalog.allTypes {
            tints[type] = resolved(NSColor(catalog.tint(of: type)))
        }
        objectTints = tints
        presetTints = [
            .red: resolved(.systemRed),
            .orange: resolved(.systemOrange),
            .yellow: resolved(.systemYellow),
            .green: resolved(.systemGreen),
            .cyan: resolved(.systemCyan),
            .purple: resolved(.systemPurple),
        ]
    }

    func objectTint(_ type: ObjectType) -> NSColor {
        objectTints[type] ?? secondaryText
    }

    func objectSymbol(_ type: ObjectType) -> String {
        catalog.symbolName(of: type)
    }

    func tint(for canvasColor: String?) -> NSColor? {
        guard let canvasColor, !canvasColor.isEmpty else { return nil }
        if let preset = CanvasColorChoice(rawValue: canvasColor) {
            return presetTints[preset]
        }
        return Self.color(fromHex: canvasColor)
    }

    func presetTint(_ choice: CanvasColorChoice) -> NSColor {
        presetTints[choice] ?? secondaryText
    }

    func edgeColor(for canvasColor: String?) -> CGColor {
        tint(for: canvasColor)?.withAlphaComponent(0.8).cgColor ?? edge
    }

    func sectionColors(for canvasColor: String?) -> (fill: CGColor, border: CGColor, label: NSColor) {
        guard let tint = tint(for: canvasColor) else {
            return (sectionFill, sectionBorder, sectionLabel)
        }
        return (
            tint.withAlphaComponent(0.07).cgColor,
            tint.withAlphaComponent(isDark ? 0.26 : 0.28).cgColor,
            tint.blended(withFraction: isDark ? 0.25 : 0.35, of: primaryText) ?? tint
        )
    }

    func cardColors(for canvasColor: String?) -> (fill: CGColor, border: CGColor) {
        guard let tint = tint(for: canvasColor),
              let base = NSColor(cgColor: cardFill),
              let fill = base.blended(withFraction: isDark ? 0.1 : 0.09, of: tint)
        else { return (cardFill, cardBorder) }
        return (fill.cgColor, tint.withAlphaComponent(isDark ? 0.4 : 0.32).cgColor)
    }

    static func color(fromHex hex: String) -> NSColor? {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") {
            digits.removeFirst()
        }
        if digits.count == 3 {
            digits = digits.map { "\($0)\($0)" }.joined()
        }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
