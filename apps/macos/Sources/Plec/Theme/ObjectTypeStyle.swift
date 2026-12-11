import PlecCore
import SwiftUI

extension ObjectType {
    static let displayOrder: [ObjectType] = [.paper, .concept, .idea, .direction]

    var symbolName: String {
        switch self {
        case .paper: "doc.text"
        case .concept: "book.closed"
        case .idea: "lightbulb"
        case .direction: "signpost.right"
        default: "doc.text"
        }
    }

    var tint: Color {
        switch self {
        case .paper: Color("TypePaper")
        case .concept: Color("TypeConcept")
        case .idea: Color("TypeIdea")
        case .direction: Color("TypeDirection")
        default: Color.gray
        }
    }

    var pluralTitle: String {
        switch self {
        case .paper: String(localized: "Papers")
        case .concept: String(localized: "Concepts")
        case .idea: String(localized: "Ideas")
        case .direction: String(localized: "Directions")
        default: id
        }
    }

    var newItemTitle: String {
        switch self {
        case .paper: String(localized: "New Paper")
        case .concept: String(localized: "New Concept")
        case .idea: String(localized: "New Idea")
        case .direction: String(localized: "New Direction")
        default: String(localized: "New object")
        }
    }

    var singularTitle: String {
        switch self {
        case .paper: String(localized: "Paper")
        case .concept: String(localized: "Concept")
        case .idea: String(localized: "Idea")
        case .direction: String(localized: "Direction")
        default: id
        }
    }
}
