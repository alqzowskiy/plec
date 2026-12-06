import Foundation

nonisolated enum CaptureStrings {
    enum Panel {
        static var title: String { String(localized: "Quick Capture", table: "Capture") }
        static var placeholder: String {
            String(localized: "Capture a thought or paste a paper link", table: "Capture")
        }
        static var editorLabel: String { String(localized: "Capture", table: "Capture") }
        static var saveTo: String { String(localized: "Save to", table: "Capture") }
        static var idea: String { String(localized: "Idea in", table: "Capture") }
        static var paper: String { String(localized: "Import paper from arXiv into", table: "Capture") }
        static var paperDoi: String { String(localized: "Import paper from DOI into", table: "Capture") }
        static var savingIdea: String { String(localized: "Saving…", table: "Capture") }
        static var askingArxiv: String { String(localized: "Asking arXiv…", table: "Capture") }
        static var askingDoi: String { String(localized: "Looking up the DOI…", table: "Capture") }
        static var chooseSpace: String { String(localized: "Choose Space", table: "Capture") }
        static var saveHelp: String {
            String(localized: "Return saves. Shift-Return adds a line.", table: "Capture")
        }
        static var needsSpaceTitle: String { String(localized: "Create a space first", table: "Capture") }
        static var needsSpaceMessage: String {
            String(
                localized: "Plura keeps everything inside a space. Create one in Plura, then capture here.",
                table: "Capture"
            )
        }
        static var openPlura: String { String(localized: "Open Plura", table: "Capture") }
    }

    enum Menu {
        static var newCapture: String { String(localized: "New Capture", table: "Capture") }
        static var openPlura: String { String(localized: "Open Plura", table: "Capture") }
        static var spaces: String { String(localized: "Spaces", table: "Capture") }
        static var quit: String { String(localized: "Quit Plura", table: "Capture") }
    }

    enum Inbox {
        static var title: String { String(localized: "Inbox", table: "Capture") }
        static var done: String { String(localized: "Done", table: "Capture") }
        static var doneHelp: String { String(localized: "Remove from the inbox", table: "Capture") }
        static func showAll(_ count: Int) -> String {
            String(localized: "Show all \(count)", table: "Capture")
        }
    }

    enum Settings {
        static var tab: String { String(localized: "Capture", table: "Capture") }
        static var enable: String { String(localized: "Capture from anywhere", table: "Capture") }
        static var shortcut: String { String(localized: "Shortcut", table: "Capture") }
        static var recording: String { String(localized: "Press a shortcut", table: "Capture") }
        static var recorderHint: String { String(localized: "Click to change the shortcut", table: "Capture") }
        static var reset: String { String(localized: "Reset", table: "Capture") }
        static var needsModifier: String {
            String(localized: "Add Command, Option or Control to the shortcut.", table: "Capture")
        }
        static var needsKey: String {
            String(localized: "Press a key together with the modifiers.", table: "Capture")
        }
        static func taken(_ shortcut: String) -> String {
            String(localized: "Another app already uses \(shortcut). Choose a different shortcut.", table: "Capture")
        }
        static func failed(_ shortcut: String, code: Int) -> String {
            String(localized: "Plura could not register \(shortcut) (error \(code)).", table: "Capture")
        }
        static var shortcutFooter: String {
            String(
                localized:
                    "Press the shortcut in any app to save a thought or a paper link to the inbox of a space. No extra permissions are needed.",
                table: "Capture"
            )
        }
        static var showMenuBar: String { String(localized: "Show Plura in the menu bar", table: "Capture") }
        static var menuBarFooter: String {
            String(
                localized:
                    "Plura keeps running after its window is closed, so the shortcut keeps working. Quit it from the menu bar item or with Command-Q.",
                table: "Capture"
            )
        }
    }

    enum Errors {
        static var missingFolder: String {
            String(localized: "The folder of this space is missing.", table: "Capture")
        }
        static var noSpace: String { String(localized: "Choose a space to save to.", table: "Capture") }
    }
}
