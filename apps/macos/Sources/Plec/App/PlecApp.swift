import PlecCore
import SwiftUI

@main
struct PlecApp: App {
    @NSApplicationDelegateAdaptor(CaptureAppDelegate.self) private var appDelegate
    @State private var model: AppModel
    @State private var updates = UpdateModel()

    init() {
        TestWindowConcealer.installIfRunningTests()
        AppearancePreference.apply(AppearancePreference.stored)
        let model = AppModel()
        _model = State(initialValue: model)
        CaptureController.shared.attach(model: model)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                model.sync.stopNow()
            }
        }
        OpenEditors.shared.failureHandler = { [weak model] message in
            model?.alertMessage = message
        }
    }

    var body: some Scene {
        Window("Plec", id: "main") {
            RootView()
                .environment(model)
                .environment(updates)
                .capturesMainWindowOpener()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .defaultLaunchBehavior(AppEnvironment.isRunningTests ? .suppressed : .presented)
        .commands {
            PlecCommands(model: model, updates: updates)
            MarkdownTableCommands()
        }
        Window("What’s New in Plec", id: WindowIdentifier.whatsNew) {
            WhatsNewView()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        ReaderScene(model: model)
        Settings {
            SettingsView()
                .environment(model)
                .environment(updates)
                .environment(\.typeCatalog, model.typeCatalog)
        }
    }
}

nonisolated enum WindowIdentifier {
    static let whatsNew = "whats-new"
}

struct PlecCommands: Commands {
    let model: AppModel
    let updates: UpdateModel
    @Environment(\.openWindow) private var openWindow

    private var newItemTitle: String {
        switch model.selection {
        case .objects(let type): model.typeCatalog.newItemTitle(of: type)
        case .board: String(localized: "New Board")
        default: String(localized: "New…")
        }
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                Task {
                    await updates.checkNow()
                }
            }
            .disabled(updates.isBusy)
        }
        CommandGroup(replacing: .help) {
            Button("Welcome Tour") {
                model.isOnboardingPresented = true
            }
            Button("What’s New") {
                openWindow(id: WindowIdentifier.whatsNew)
            }
            Divider()
            Link("Plec on GitHub", destination: AppEnvironment.repositoryURL)
        }
        CommandGroup(replacing: .newItem) {
            Button(newItemTitle) {
                Task {
                    await model.createItemForCurrentSection()
                }
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("New Board") {
                Task {
                    await model.createBoard()
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Space…") {
                model.isNewSpacePresented = true
            }
            Divider()
            if model.typeCatalog.hasPapers {
                Button("Import Paper…") {
                    model.isArxivImportPresented = true
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            }
            Menu("Export") {
                Button("Space as Web Page…") {
                    Task {
                        await SpaceExporter.chooseDestinationAndExport(.html, model: model)
                    }
                }
                Button("Space as PDF…") {
                    Task {
                        await SpaceExporter.chooseDestinationAndExport(.pdf, model: model)
                    }
                }
                if model.typeCatalog.hasPapers {
                    Button("Papers as BibTeX…") {
                        Task {
                            await SpaceExporter.chooseDestinationAndExport(.bibtex, model: model)
                        }
                    }
                }
            }
            .disabled(model.client == nil)
            Divider()
            Button("Move to Trash") {
                if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                    textView.deleteToBeginningOfLine(nil)
                } else if BoardCanvasView.handleMenuShortcut(NSApp.currentEvent, in: NSApp.keyWindow) {
                    return
                } else {
                    Task {
                        await model.trashSelection()
                    }
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(!model.canTrashSelection)
        }
        CommandGroup(after: .newItem) {
            Button(CaptureStrings.Menu.newCapture) {
                CaptureController.shared.toggle()
            }
        }
        CommandGroup(after: .textEditing) {
            Button("Filter List") {
                model.requestListSearchFocus()
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        CommandMenu("Go") {
            Button("Back") {
                model.goBack()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!model.canGoBack)
            Button("Forward") {
                model.goForward()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!model.canGoForward)
            Divider()
            Button("Quick Open…") {
                withAnimation(Motion.quick) {
                    model.isQuickOpenPresented.toggle()
                }
            }
            .keyboardShortcut("k", modifiers: .command)
            Divider()
            Button("Home") {
                if BoardCanvasView.handleMenuShortcut(NSApp.currentEvent, in: NSApp.keyWindow) {
                    return
                }
                model.selection = .home
                model.selectedObjectID = nil
            }
            .keyboardShortcut("0", modifiers: .command)
            ForEach(Array(model.typeCatalog.visibleAppearances.enumerated()), id: \.element.type) { index, appearance in
                if index < 9 {
                    Button(appearance.pluralTitle) {
                        model.select(type: appearance.type)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                } else {
                    Button(appearance.pluralTitle) {
                        model.select(type: appearance.type)
                    }
                }
            }
        }
    }
}
