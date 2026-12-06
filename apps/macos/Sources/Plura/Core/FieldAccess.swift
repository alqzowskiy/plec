import Foundation
import PluraCore

nonisolated extension Array where Element == Field {
    func value(named name: String) -> FieldValue? {
        first { $0.name == name }?.value
    }

    func text(_ name: String) -> String? {
        if case .text(let value) = value(named: name) {
            return value
        }
        return nil
    }

    func integer(_ name: String) -> Int64? {
        if case .integer(let value) = value(named: name) {
            return value
        }
        return nil
    }

    func list(_ name: String) -> [String] {
        if case .list(let values) = value(named: name) {
            return values
        }
        return []
    }
}

nonisolated extension PluraFailure {
    var message: String {
        switch self {
        case .NotFound(let message),
            .InvalidArgument(let message),
            .Storage(let message),
            .Network(let message):
            message
        case .RevisionConflict(let message, _):
            message
        }
    }

    var isRevisionConflict: Bool {
        if case .RevisionConflict = self {
            return true
        }
        return false
    }
}

nonisolated func describe(_ error: any Error) -> String {
    if let failure = error as? PluraFailure {
        return failure.message
    }
    return error.localizedDescription
}

nonisolated enum DisplayText {
    static func choice(_ value: String) -> String {
        switch value {
        case "supports": String(localized: "Supports")
        case "contradicts": String(localized: "Contradicts")
        case "neutral": String(localized: "Neutral")
        case "unknown": String(localized: "Unknown")
        case "to_read": String(localized: "To read")
        case "reading": String(localized: "Reading")
        case "read": String(localized: "Read")
        case "raw": String(localized: "Raw")
        case "developing": String(localized: "Developing")
        case "tested": String(localized: "Tested")
        case "dropped": String(localized: "Dropped")
        case "diagnose": String(localized: "Diagnosis")
        case "gaps": String(localized: "Gap discovery")
        case "collect": String(localized: "Data collection")
        case "train": String(localized: "Training")
        case "measure": String(localized: "Measurement")
        default: value
        }
    }

    static func fieldName(_ name: String) -> String {
        switch name {
        case "authors": String(localized: "Authors")
        case "year": String(localized: "Year")
        case "venue": String(localized: "Venue")
        case "url": String(localized: "Link")
        case "arxiv_id": String(localized: "arXiv")
        case "doi": String(localized: "DOI")
        case "abstract": String(localized: "Abstract")
        case "pdf": String(localized: "PDF")
        case "directions": String(localized: "Directions")
        case "method": String(localized: "Method")
        case "metric": String(localized: "Metric")
        case "stance": String(localized: "Stance")
        case "status": String(localized: "Status")
        case "aliases": String(localized: "Aliases")
        case "pipeline_stage": String(localized: "Pipeline stage")
        case "description": String(localized: "Description")
        default: name
        }
    }

    static func fieldSymbol(_ name: String) -> String {
        switch name {
        case "authors": "person.2"
        case "year": "calendar"
        case "venue": "building.columns"
        case "url": "link"
        case "arxiv_id": "doc.text.magnifyingglass"
        case "doi": "barcode"
        case "abstract", "description": "text.alignleft"
        case "pdf": "doc.richtext"
        case "directions": "signpost.right"
        case "method": "flask"
        case "metric": "ruler"
        case "stance": "arrow.up.right.circle"
        case "status": "circle.lefthalf.filled"
        case "aliases": "character.textbox"
        case "pipeline_stage": "arrow.right.to.line"
        case "tags": "number"
        default: "circle.dotted"
        }
    }

    static func relation(_ type: RelationType) -> String {
        switch type {
        case .relatesTo: String(localized: "Relates to")
        case .supports: String(localized: "Supports")
        case .contradicts: String(localized: "Contradicts")
        case .buildsOn: String(localized: "Builds on")
        case .partOf: String(localized: "Part of")
        }
    }

    static func backlinkKind(_ kind: String) -> String {
        switch kind {
        case "link": String(localized: "Mentions this")
        case "direction": String(localized: "Filed under this direction")
        case "relates_to": String(localized: "Relates to this")
        case "supports": String(localized: "Supports this")
        case "contradicts": String(localized: "Contradicts this")
        case "builds_on": String(localized: "Builds on this")
        case "part_of": String(localized: "Part of this")
        default: kind
        }
    }
}
