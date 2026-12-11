import AppKit
import PlecCore
import SwiftUI

nonisolated extension ObjectType {
    static let builtIns: [ObjectType] = [.paper, .concept, .idea, .direction]

    init(builtin kind: BuiltinKind) {
        switch kind {
        case .paper: self = .paper
        case .concept: self = .concept
        case .idea: self = .idea
        case .direction: self = .direction
        }
    }

    var builtinKind: BuiltinKind? {
        switch self {
        case .paper: .paper
        case .concept: .concept
        case .idea: .idea
        case .direction: .direction
        default: nil
        }
    }
}

nonisolated enum TypePalette {
    static let colors: [TypeColor] = [.blue, .green, .orange, .purple, .pink, .red, .yellow, .teal, .gray, .brown]

    static func tint(_ color: TypeColor) -> Color {
        switch color {
        case .blue: Color("TypePaper")
        case .green: Color("TypeConcept")
        case .orange: Color("TypeIdea")
        case .purple: Color("TypeDirection")
        case .pink: pink
        case .red: red
        case .yellow: yellow
        case .teal: teal
        case .gray: gray
        case .brown: brown
        }
    }

    static func name(_ color: TypeColor) -> String {
        switch color {
        case .blue: String(localized: "Blue")
        case .green: String(localized: "Green")
        case .orange: String(localized: "Orange")
        case .purple: String(localized: "Purple")
        case .pink: String(localized: "Pink")
        case .red: String(localized: "Red")
        case .yellow: String(localized: "Yellow")
        case .teal: String(localized: "Teal")
        case .gray: String(localized: "Gray")
        case .brown: String(localized: "Brown")
        }
    }

    static func builtinColor(_ kind: BuiltinKind) -> TypeColor {
        switch kind {
        case .paper: .blue
        case .concept: .green
        case .idea: .orange
        case .direction: .purple
        }
    }

    private static let pink = tone(light: 0xC2477E, dark: 0xE57CA8)
    private static let red = tone(light: 0xC4473D, dark: 0xEC746A)
    private static let yellow = tone(light: 0xAD8510, dark: 0xE0BC4C)
    private static let teal = tone(light: 0x2B8A91, dark: 0x60BEC4)
    private static let gray = tone(light: 0x6C7079, dark: 0x9EA2AB)
    private static let brown = tone(light: 0x8C684A, dark: 0xC09A7C)

    private static func tone(light: UInt32, dark: UInt32) -> Color {
        let lightColor = color(light)
        let darkColor = color(dark)
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
            }
        )
    }

    private static func color(_ value: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

nonisolated enum TypeSymbol {
    static let fallback = "doc.text"

    static let curated: [String] = [
        "doc.text", "note.text", "text.book.closed", "book.closed",
        "character.book.closed", "bookmark", "lightbulb", "quote.bubble",
        "checklist", "checkmark.circle", "checkmark.seal", "flag",
        "calendar", "clock", "target", "signpost.right",
        "person", "person.2", "building.2", "mappin.and.ellipse",
        "globe", "house", "star", "tag",
        "chevron.left.forwardslash.chevron.right", "terminal", "shippingbox", "cube",
        "ladybug", "photo", "film", "music.note",
    ]

    static func resolved(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil else {
            return fallback
        }
        return trimmed
    }

    static func builtinSymbol(_ kind: BuiltinKind) -> String {
        switch kind {
        case .paper: "doc.text"
        case .concept: "book.closed"
        case .idea: "lightbulb"
        case .direction: "signpost.right"
        }
    }
}

nonisolated struct TypeAppearance: Hashable, Sendable {
    let type: ObjectType
    let builtin: BuiltinKind?
    let symbolName: String
    let color: TypeColor
    let pluralTitle: String
    let singularTitle: String
    let isHidden: Bool
    let hasCustomPlural: Bool
    let hasCustomSingular: Bool

    var tint: Color {
        TypePalette.tint(color)
    }

    private var builtinSingular: BuiltinKind? {
        hasCustomSingular ? nil : builtin
    }

    private var builtinPlural: BuiltinKind? {
        hasCustomPlural ? nil : builtin
    }

    private var lowercasedSingular: String {
        guard let first = singularTitle.first else {
            return singularTitle
        }
        let second = singularTitle.dropFirst().first
        if let second, second.isUppercase {
            return singularTitle
        }
        return first.lowercased() + singularTitle.dropFirst()
    }

    var newItemTitle: String {
        switch builtinSingular {
        case .paper: String(localized: "New Paper")
        case .concept: String(localized: "New Concept")
        case .idea: String(localized: "New Idea")
        case .direction: String(localized: "New Direction")
        case nil: String(localized: "New \(singularTitle)")
        }
    }

    var namePrompt: String {
        switch builtinSingular {
        case .paper: String(localized: "Name this paper")
        case .concept: String(localized: "Name this concept")
        case .idea: String(localized: "Name this idea")
        case .direction: String(localized: "Name this direction")
        case nil: String(localized: "Name this \(lowercasedSingular)")
        }
    }

    var bodyGuidance: String? {
        switch builtin {
        case .paper:
            nil
        case .concept:
            String(localized: "Define it in a sentence or two.\nGive an example of where it shows up.\nType [[ to link the papers and ideas it comes from.")
        case .idea:
            String(localized: "State the claim in one sentence.\nWhy might it be true? Link the papers and concepts behind it with [[.\nHow would you test it?")
        case .direction:
            String(localized: "What does this direction cover, and what does it leave out?\nWhich questions are still open?")
        case nil:
            String(localized: "Write anything here. Type [[ to link another note.")
        }
    }

    func createTitle(named name: String) -> String {
        switch builtinSingular {
        case .paper: String(localized: "Create Paper named “\(name)”")
        case .concept: String(localized: "Create Concept named “\(name)”")
        case .idea: String(localized: "Create Idea named “\(name)”")
        case .direction: String(localized: "Create Direction named “\(name)”")
        case nil: String(localized: "Create “\(name)” in \(pluralTitle)")
        }
    }

    var filterPrompt: String {
        switch builtinPlural {
        case .paper: String(localized: "Filter Papers")
        case .concept: String(localized: "Filter Concepts")
        case .idea: String(localized: "Filter Ideas")
        case .direction: String(localized: "Filter Directions")
        case nil: String(localized: "Filter \(pluralTitle)")
        }
    }

    static func builtin(_ kind: BuiltinKind) -> TypeAppearance {
        TypeAppearance(
            type: ObjectType(builtin: kind),
            builtin: kind,
            symbolName: TypeSymbol.builtinSymbol(kind),
            color: TypePalette.builtinColor(kind),
            pluralTitle: builtinPluralTitle(kind),
            singularTitle: builtinSingularTitle(kind),
            isHidden: false,
            hasCustomPlural: false,
            hasCustomSingular: false
        )
    }

    static func unknown(_ type: ObjectType) -> TypeAppearance {
        if let kind = type.builtinKind {
            return builtin(kind)
        }
        return TypeAppearance(
            type: type,
            builtin: nil,
            symbolName: TypeSymbol.fallback,
            color: .gray,
            pluralTitle: type.id,
            singularTitle: type.id,
            isHidden: false,
            hasCustomPlural: true,
            hasCustomSingular: true
        )
    }

    init(definition: TypeDefinition) {
        let name = definition.name.flatMap(Self.cleaned)
        let singular = definition.singular.flatMap(Self.cleaned)
        let kind = definition.builtin
        type = definition.id
        builtin = kind
        symbolName = TypeSymbol.resolved(definition.icon)
        color = definition.color
        isHidden = definition.hidden
        hasCustomPlural = kind == nil || name != nil
        hasCustomSingular = kind == nil || singular != nil
        let fallbackPlural = kind.map(Self.builtinPluralTitle) ?? definition.id.id
        let fallbackSingular = kind.map(Self.builtinSingularTitle) ?? name ?? definition.id.id
        pluralTitle = name ?? fallbackPlural
        singularTitle = singular ?? fallbackSingular
    }

    private init(
        type: ObjectType,
        builtin: BuiltinKind?,
        symbolName: String,
        color: TypeColor,
        pluralTitle: String,
        singularTitle: String,
        isHidden: Bool,
        hasCustomPlural: Bool,
        hasCustomSingular: Bool
    ) {
        self.type = type
        self.builtin = builtin
        self.symbolName = symbolName
        self.color = color
        self.pluralTitle = pluralTitle
        self.singularTitle = singularTitle
        self.isHidden = isHidden
        self.hasCustomPlural = hasCustomPlural
        self.hasCustomSingular = hasCustomSingular
    }

    private static func cleaned(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func builtinPluralTitle(_ kind: BuiltinKind) -> String {
        switch kind {
        case .paper: String(localized: "Papers")
        case .concept: String(localized: "Concepts")
        case .idea: String(localized: "Ideas")
        case .direction: String(localized: "Directions")
        }
    }

    static func builtinSingularTitle(_ kind: BuiltinKind) -> String {
        switch kind {
        case .paper: String(localized: "Paper")
        case .concept: String(localized: "Concept")
        case .idea: String(localized: "Idea")
        case .direction: String(localized: "Direction")
        }
    }
}

nonisolated struct TypeCatalog: Equatable, Sendable {
    let definitions: [TypeDefinition]
    let allTypes: [ObjectType]
    private let appearances: [ObjectType: TypeAppearance]

    init(definitions: [TypeDefinition]) {
        self.definitions = definitions
        if definitions.isEmpty {
            let builtIns = ObjectType.builtIns.compactMap(\.builtinKind).map(TypeAppearance.builtin)
            allTypes = builtIns.map(\.type)
            appearances = Dictionary(builtIns.map { ($0.type, $0) }) { first, _ in first }
        } else {
            let made = definitions.map(TypeAppearance.init(definition:))
            allTypes = made.map(\.type)
            appearances = Dictionary(made.map { ($0.type, $0) }) { first, _ in first }
        }
    }

    static let research = TypeCatalog(definitions: [])

    static func == (lhs: TypeCatalog, rhs: TypeCatalog) -> Bool {
        lhs.definitions == rhs.definitions
    }

    var visibleTypes: [ObjectType] {
        allTypes.filter { appearances[$0]?.isHidden != true }
    }

    var visibleAppearances: [TypeAppearance] {
        visibleTypes.map(appearance(of:))
    }

    var creatableTypes: [ObjectType] {
        let visible = visibleTypes
        return visible.filter { $0 != .paper } + visible.filter { $0 == .paper }
    }

    var hasPapers: Bool {
        isVisible(.paper)
    }

    var isResearchLike: Bool {
        visibleTypes == ObjectType.builtIns && visibleAppearances.allSatisfy { !$0.hasCustomPlural }
    }

    func contains(_ type: ObjectType) -> Bool {
        appearances[type] != nil
    }

    func isVisible(_ type: ObjectType) -> Bool {
        appearances[type].map { !$0.isHidden } ?? false
    }

    func appearance(of type: ObjectType) -> TypeAppearance {
        appearances[type] ?? .unknown(type)
    }

    func definition(of type: ObjectType) -> TypeDefinition? {
        definitions.first { $0.id == type }
    }

    func symbolName(of type: ObjectType) -> String {
        appearance(of: type).symbolName
    }

    func tint(of type: ObjectType) -> Color {
        appearance(of: type).tint
    }

    func pluralTitle(of type: ObjectType) -> String {
        appearance(of: type).pluralTitle
    }

    func singularTitle(of type: ObjectType) -> String {
        appearance(of: type).singularTitle
    }

    func newItemTitle(of type: ObjectType) -> String {
        appearance(of: type).newItemTitle
    }
}

extension EnvironmentValues {
    @Entry var typeCatalog: TypeCatalog = .research
}
