import Foundation

nonisolated enum ReaderStrings {
    enum Entry {
        static var windowTitle: String { String(localized: "Reader", table: "Reader") }
        static var read: String { String(localized: "Read", table: "Reader") }
        static var readHelp: String {
            String(localized: "Read the PDF in Plec, highlight passages and quote them into the note", table: "Reader")
        }
    }

    enum Toolbar {
        static var zoomIn: String { String(localized: "Zoom In", table: "Reader") }
        static var zoomOut: String { String(localized: "Zoom Out", table: "Reader") }
        static var zoom: String { String(localized: "Zoom", table: "Reader") }
        static var fitWidth: String { String(localized: "Fit Width", table: "Reader") }
        static var actualSize: String { String(localized: "Actual Size", table: "Reader") }
        static var page: String { String(localized: "Page", table: "Reader") }
        static var goToPage: String { String(localized: "Go to Page (⌥⌘G)", table: "Reader") }
        static func pageCount(_ count: Int) -> String {
            String(localized: "of \(count)", table: "Reader")
        }
        static func pagePosition(_ page: Int, of count: Int) -> String {
            String(localized: "Page \(page) of \(count)", table: "Reader")
        }
        static var highlight: String { String(localized: "Highlight", table: "Reader") }
        static var highlightHelp: String { String(localized: "Highlight the selected text (⌃⌘H)", table: "Reader") }
        static var addToNote: String { String(localized: "Add to Note", table: "Reader") }
        static var addToNoteHelp: String {
            String(localized: "Quote the selected text in the paper’s note (⌃⌘N)", table: "Reader")
        }
        static var find: String { String(localized: "Find", table: "Reader") }
        static var findHelp: String { String(localized: "Find in Document (⌘F)", table: "Reader") }
    }

    enum Find {
        static var placeholder: String { String(localized: "Find in document", table: "Reader") }
        static var next: String { String(localized: "Next Match", table: "Reader") }
        static var previous: String { String(localized: "Previous Match", table: "Reader") }
        static var done: String { String(localized: "Done", table: "Reader") }
        static var noMatches: String { String(localized: "No matches", table: "Reader") }
        static func position(_ index: Int, of count: Int) -> String {
            String(localized: "\(index) of \(count)", table: "Reader")
        }
    }

    enum Sidebar {
        static var content: String { String(localized: "Sidebar Content", table: "Reader") }
        static var thumbnails: String { String(localized: "Thumbnails", table: "Reader") }
        static var outline: String { String(localized: "Outline", table: "Reader") }
        static var highlights: String { String(localized: "Highlights", table: "Reader") }
        static var noOutline: String { String(localized: "This PDF has no outline.", table: "Reader") }
        static var noHighlightsTitle: String { String(localized: "No highlights yet", table: "Reader") }
        static var noHighlightsMessage: String {
            String(localized: "Select text and press ⌃⌘H to highlight it.", table: "Reader")
        }
        static var highlightWithoutText: String { String(localized: "Highlight without text", table: "Reader") }
        static func page(_ number: Int) -> String {
            String(localized: "p. \(number)", table: "Reader")
        }
        static func highlightLabel(page: Int, text: String) -> String {
            String(localized: "Highlight on page \(page): \(text)", table: "Reader")
        }
    }

    enum Menu {
        static var highlightColor: String { String(localized: "Highlight Color", table: "Reader") }
        static var copyText: String { String(localized: "Copy Text", table: "Reader") }
        static var removeHighlight: String { String(localized: "Remove Highlight", table: "Reader") }
        static var changeColor: String { String(localized: "Change Highlight Color", table: "Reader") }
    }

    enum Colors {
        static var yellow: String { String(localized: "Yellow", table: "Reader") }
        static var green: String { String(localized: "Green", table: "Reader") }
        static var pink: String { String(localized: "Pink", table: "Reader") }
        static var blue: String { String(localized: "Blue", table: "Reader") }
    }

    enum States {
        static var noFileTitle: String { String(localized: "This paper has no PDF", table: "Reader") }
        static var noFileMessage: String {
            String(
                localized: "Add the PDF to the paper first. For arXiv papers, use Download PDF in the paper’s properties.",
                table: "Reader"
            )
        }
        static var missingTitle: String { String(localized: "The PDF file is missing", table: "Reader") }
        static func missingMessage(_ path: String) -> String {
            String(localized: "It should be at \(path). It may have been moved, renamed or deleted.", table: "Reader")
        }
        static var notPDFTitle: String { String(localized: "This file is not a PDF", table: "Reader") }
        static func notPDFMessage(_ name: String) -> String {
            String(
                localized: "\(name) could not be read as a PDF document. It may be damaged, or it may be a file of another kind.",
                table: "Reader"
            )
        }
        static var lockedTitle: String { String(localized: "This PDF is password protected", table: "Reader") }
        static var lockedMessage: String {
            String(
                localized: "Enter its password to read it. Highlights cannot be saved into a protected file, but quotes still work.",
                table: "Reader"
            )
        }
        static var password: String { String(localized: "Password", table: "Reader") }
        static var unlock: String { String(localized: "Unlock", table: "Reader") }
        static var wrongPassword: String { String(localized: "That password did not work. Try again.", table: "Reader") }
        static var unavailableTitle: String { String(localized: "This paper is not available", table: "Reader") }
        static var unavailableMessage: String {
            String(
                localized: "It may have been moved to the Trash, or it belongs to a space that is not open right now.",
                table: "Reader"
            )
        }
        static var showInFinder: String { String(localized: "Show in Finder", table: "Reader") }
    }

    enum Pane {
        static var label: String { String(localized: "PDF of the paper", table: "Reader") }
        static var showPDF: String { String(localized: "Show PDF", table: "Reader") }
        static var hidePDF: String { String(localized: "Hide PDF", table: "Reader") }
        static var openInWindow: String { String(localized: "Open in Reader Window", table: "Reader") }
        static var noPDFTitle: String { String(localized: "No PDF yet", table: "Reader") }
        static var noPDFArxivMessage: String {
            String(
                localized: "Download it from arXiv, or attach a file you already have. You can also drop a PDF here.",
                table: "Reader"
            )
        }
        static var noPDFMessage: String {
            String(
                localized: "Attach the paper’s PDF to read it next to your notes. You can also drop a PDF here.",
                table: "Reader"
            )
        }
        static var downloadPDF: String { String(localized: "Download PDF", table: "Reader") }
        static var attachPDF: String { String(localized: "Attach PDF…", table: "Reader") }
        static var downloadingTitle: String { String(localized: "Downloading the PDF from arXiv", table: "Reader") }
        static var waitingTitle: String { String(localized: "Waiting to download", table: "Reader") }
        static var waitingMessage: String { String(localized: "Other PDFs are downloading first.", table: "Reader") }
        static func received(_ received: String, of total: String) -> String {
            String(localized: "\(received) of \(total)", table: "Reader")
        }
        static var failedTitle: String { String(localized: "The PDF could not be downloaded", table: "Reader") }
        static var failedMessage: String {
            String(localized: "Check the connection and try again, or attach the file yourself.", table: "Reader")
        }
        static var tryAgain: String { String(localized: "Try Again", table: "Reader") }
    }

    enum Banners {
        static var noTextLayer: String {
            String(
                localized: "This PDF has no text layer, so its text cannot be selected, highlighted or quoted. It is probably a scan.",
                table: "Reader"
            )
        }
        static var readOnly: String {
            String(
                localized: "This PDF is protected from changes, so highlights cannot be saved into it. Quotes still work.",
                table: "Reader"
            )
        }
        static var noCopying: String {
            String(localized: "This PDF does not allow copying its text, so quotes are turned off.", table: "Reader")
        }
    }

    enum Notices {
        static var quoteAdded: String { String(localized: "Added to the note", table: "Reader") }
        static var reloaded: String {
            String(localized: "The PDF was changed in another app and has been reloaded", table: "Reader")
        }
        static var reloadedTryAgain: String {
            String(
                localized: "The PDF was changed in another app and has been reloaded. Please try again.",
                table: "Reader"
            )
        }
    }

    enum Failures {
        static var saveTitle: String { String(localized: "The highlight could not be saved", table: "Reader") }
        static func saveMessage(_ reason: String) -> String {
            String(localized: "The PDF file was left as it was. \(reason)", table: "Reader")
        }
        static var quoteTitle: String { String(localized: "The quote could not be added", table: "Reader") }
        static var unreadableOutput: String {
            String(localized: "The updated document could not be read back, so it was not written.", table: "Reader")
        }
        static var ok: String { String(localized: "OK", table: "Reader") }
    }
}
