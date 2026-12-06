import AppKit
import SwiftUI

enum MarkdownEditorCommand: CaseIterable {
    case insertTable
    case addTableRow
    case addTableColumn
    case deleteTableRow
    case deleteTableColumn

    var title: String {
        switch self {
        case .insertTable: String(localized: "Insert Table", table: "Editor")
        case .addTableRow: String(localized: "Add Row", table: "Editor")
        case .addTableColumn: String(localized: "Add Column", table: "Editor")
        case .deleteTableRow: String(localized: "Delete Row", table: "Editor")
        case .deleteTableColumn: String(localized: "Delete Column", table: "Editor")
        }
    }

    var selector: Selector {
        switch self {
        case .insertTable: #selector(MarkdownTextView.insertMarkdownTable(_:))
        case .addTableRow: #selector(MarkdownTextView.addMarkdownTableRow(_:))
        case .addTableColumn: #selector(MarkdownTextView.addMarkdownTableColumn(_:))
        case .deleteTableRow: #selector(MarkdownTextView.deleteMarkdownTableRow(_:))
        case .deleteTableColumn: #selector(MarkdownTextView.deleteMarkdownTableColumn(_:))
        }
    }

    @discardableResult
    func send() -> Bool {
        NSApp.sendAction(selector, to: nil, from: nil)
    }
}

struct MarkdownTableCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .textFormatting) {
            Menu(String(localized: "Table", table: "Editor")) {
                ForEach(MarkdownEditorCommand.allCases, id: \.self) { command in
                    Button(command.title) {
                        command.send()
                    }
                    if command == .insertTable {
                        Divider()
                    }
                }
            }
        }
    }
}
