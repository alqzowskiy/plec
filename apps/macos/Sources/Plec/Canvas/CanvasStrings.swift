import Foundation

enum CanvasStrings {
    enum Undo {
        static var move: String { String(localized: "undo.move", defaultValue: "Move", table: "Canvas") }
        static var resize: String { String(localized: "undo.resize", defaultValue: "Resize", table: "Canvas") }
        static var addNote: String { String(localized: "undo.addNote", defaultValue: "Add Note", table: "Canvas") }
        static var addSection: String { String(localized: "undo.addSection", defaultValue: "Add Section", table: "Canvas") }
        static var addArrow: String { String(localized: "undo.addArrow", defaultValue: "Add Arrow", table: "Canvas") }
        static var addObject: String { String(localized: "undo.addObject", defaultValue: "Add Object", table: "Canvas") }
        static var editNote: String { String(localized: "undo.editNote", defaultValue: "Edit Note", table: "Canvas") }
        static var renameSection: String { String(localized: "undo.renameSection", defaultValue: "Rename Section", table: "Canvas") }
        static var editArrowLabel: String { String(localized: "undo.editArrowLabel", defaultValue: "Edit Arrow Label", table: "Canvas") }
        static var delete: String { String(localized: "undo.delete", defaultValue: "Delete", table: "Canvas") }
        static var cut: String { String(localized: "undo.cut", defaultValue: "Cut", table: "Canvas") }
        static var paste: String { String(localized: "undo.paste", defaultValue: "Paste", table: "Canvas") }
        static var duplicate: String { String(localized: "undo.duplicate", defaultValue: "Duplicate", table: "Canvas") }
        static var nudge: String { String(localized: "undo.nudge", defaultValue: "Nudge", table: "Canvas") }
        static var changeColor: String { String(localized: "undo.changeColor", defaultValue: "Change Color", table: "Canvas") }
        static var reverseArrow: String { String(localized: "undo.reverseArrow", defaultValue: "Reverse Arrow", table: "Canvas") }
    }

    enum Menu {
        static var open: String { String(localized: "Open", table: "Canvas") }
        static var editText: String { String(localized: "Edit Text", table: "Canvas") }
        static var renameSection: String { String(localized: "Rename Section", table: "Canvas") }
        static var editLabel: String { String(localized: "Edit Label", table: "Canvas") }
        static var reverseDirection: String { String(localized: "Reverse Direction", table: "Canvas") }
        static var groupInSection: String { String(localized: "Group in Section", table: "Canvas") }
        static var color: String { String(localized: "Color", table: "Canvas") }
        static var noColor: String { String(localized: "No Color", table: "Canvas") }
        static var cut: String { String(localized: "Cut", table: "Canvas") }
        static var copy: String { String(localized: "Copy", table: "Canvas") }
        static var paste: String { String(localized: "Paste", table: "Canvas") }
        static var duplicate: String { String(localized: "Duplicate", table: "Canvas") }
        static var delete: String { String(localized: "Delete", table: "Canvas") }
        static var selectAll: String { String(localized: "Select All", table: "Canvas") }
        static var addNote: String { String(localized: "Add Note", table: "Canvas") }
        static var addSection: String { String(localized: "Add Section", table: "Canvas") }
        static var zoomToFit: String { String(localized: "Zoom to Fit", table: "Canvas") }
        static var actualSize: String { String(localized: "Actual Size", table: "Canvas") }
    }

    enum Controls {
        static var zoomIn: String { String(localized: "Zoom In", table: "Canvas") }
        static var zoomOut: String { String(localized: "Zoom Out", table: "Canvas") }
        static var resetZoom: String { String(localized: "Actual Size", table: "Canvas") }
        static var zoomToFit: String { String(localized: "Zoom to Fit", table: "Canvas") }
        static var addNote: String { String(localized: "Add Note", table: "Canvas") }
        static var addSection: String { String(localized: "Add Section", table: "Canvas") }
        static var controlsLabel: String { String(localized: "Board Controls", table: "Canvas") }
    }

    enum Content {
        static var defaultSectionLabel: String { String(localized: "Section", table: "Canvas") }
        static var missingObject: String { String(localized: "Missing object", table: "Canvas") }
        static var emptyNote: String { String(localized: "Empty note", table: "Canvas") }
        static var emptyTitle: String { String(localized: "Start with a note", table: "Canvas") }
        static var emptyMessage: String {
            String(localized: "Double-click anywhere to write a note, or drag objects here from the sidebar.", table: "Canvas")
        }
    }

    enum Colors {
        static var red: String { String(localized: "Red", table: "Canvas") }
        static var orange: String { String(localized: "Orange", table: "Canvas") }
        static var yellow: String { String(localized: "Yellow", table: "Canvas") }
        static var green: String { String(localized: "Green", table: "Canvas") }
        static var cyan: String { String(localized: "Cyan", table: "Canvas") }
        static var purple: String { String(localized: "Purple", table: "Canvas") }
    }

    enum Accessibility {
        static var board: String { String(localized: "Board", table: "Canvas") }
        static func object(type: String, title: String) -> String {
            String(localized: "\(type): \(title)", table: "Canvas")
        }
        static func note(_ text: String) -> String {
            String(localized: "Note: \(text)", table: "Canvas")
        }
        static func section(_ label: String) -> String {
            String(localized: "Section: \(label)", table: "Canvas")
        }
        static func file(_ name: String) -> String {
            String(localized: "File: \(name)", table: "Canvas")
        }
        static func link(_ url: String) -> String {
            String(localized: "Link: \(url)", table: "Canvas")
        }
        static func arrow(from source: String, to target: String) -> String {
            String(localized: "Arrow from \(source) to \(target)", table: "Canvas")
        }
    }
}

extension CanvasColorChoice {
    var title: String {
        switch self {
        case .red: CanvasStrings.Colors.red
        case .orange: CanvasStrings.Colors.orange
        case .yellow: CanvasStrings.Colors.yellow
        case .green: CanvasStrings.Colors.green
        case .cyan: CanvasStrings.Colors.cyan
        case .purple: CanvasStrings.Colors.purple
        }
    }
}
