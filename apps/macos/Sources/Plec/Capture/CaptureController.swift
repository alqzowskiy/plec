import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class CaptureController {
    static let shared = CaptureController()
    static let mainWindowID = "main"

    private(set) var isEnabled: Bool
    private(set) var showsMenuBarItem: Bool
    private(set) var shortcut: CaptureShortcut
    private(set) var registrationFailure: HotKeyError?
    private(set) var failedShortcut: CaptureShortcut?

    @ObservationIgnored var mainWindowOpener: (() -> Void)?
    @ObservationIgnored private let store: CaptureShortcutStore
    @ObservationIgnored private let hotKeys: any HotKeyRegistering
    @ObservationIgnored private var menuBar: (any MenuBarInstalling)?
    @ObservationIgnored private var app: AppModel?
    @ObservationIgnored private var presenter: CapturePanelController?
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var hasStarted = false

    init(
        defaults: UserDefaults = .standard,
        hotKeys: any HotKeyRegistering = CarbonHotKeys(),
        menuBar: (any MenuBarInstalling)? = nil,
        isLive: Bool = !AppEnvironment.isRunningTests
    ) {
        let store = CaptureShortcutStore(defaults: defaults)
        self.store = store
        self.hotKeys = hotKeys
        self.menuBar = menuBar
        self.isLive = isLive
        isEnabled = store.isEnabled
        showsMenuBarItem = store.showsMenuBarItem
        shortcut = store.shortcut
    }

    var failureMessage: String? {
        guard let registrationFailure else {
            return nil
        }
        let subject = (failedShortcut ?? shortcut).displayString
        switch registrationFailure {
        case .taken: return CaptureStrings.Settings.taken(subject)
        case .failed(let code): return CaptureStrings.Settings.failed(subject, code: code)
        }
    }

    func attach(model: AppModel) {
        app = model
    }

    func start() {
        guard isLive, !hasStarted else {
            return
        }
        hasStarted = true
        if menuBar == nil, !AppEnvironment.isRunningTests {
            menuBar = CaptureStatusItem(actions: menuActions())
        }
        applyRegistration()
        applyMenuBar()
    }

    func stop() {
        hotKeys.unregister()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else {
            return
        }
        isEnabled = enabled
        store.isEnabled = enabled
        applyRegistration()
    }

    func setShowsMenuBarItem(_ shows: Bool) {
        guard shows != showsMenuBarItem else {
            return
        }
        showsMenuBarItem = shows
        store.showsMenuBarItem = shows
        applyMenuBar()
    }

    @discardableResult
    func setShortcut(_ newShortcut: CaptureShortcut) -> Bool {
        guard newShortcut.isValid else {
            return false
        }
        guard newShortcut != shortcut else {
            if registrationFailure != nil {
                applyRegistration()
            }
            return registrationFailure == nil
        }
        if isEnabled, hasStarted {
            do {
                try hotKeys.register(newShortcut) { [weak self] in
                    self?.toggle()
                }
            } catch {
                registrationFailure = error
                failedShortcut = newShortcut
                return false
            }
        }
        shortcut = newShortcut
        store.shortcut = newShortcut
        failedShortcut = nil
        registrationFailure = nil
        return true
    }

    func resetShortcut() {
        setShortcut(.standard)
    }

    func toggle() {
        guard !AppEnvironment.isRunningTests, let presenter = resolvePresenter() else {
            return
        }
        presenter.toggle()
    }

    func openMainWindow() {
        presenter?.hide()
        NSApp.activate()
        if let mainWindowOpener {
            mainWindowOpener()
        } else {
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }

    private func applyRegistration() {
        hotKeys.unregister()
        registrationFailure = nil
        failedShortcut = nil
        guard isEnabled, hasStarted else {
            return
        }
        do {
            try hotKeys.register(shortcut) { [weak self] in
                self?.toggle()
            }
        } catch {
            registrationFailure = error
            failedShortcut = shortcut
        }
    }

    private func applyMenuBar() {
        guard hasStarted else {
            return
        }
        if showsMenuBarItem {
            menuBar?.install()
        } else {
            menuBar?.remove()
        }
    }

    private func menuActions() -> CaptureStatusItem.Actions {
        CaptureStatusItem.Actions(
            newCapture: { [weak self] in
                self?.toggle()
            },
            openApp: { [weak self] in
                self?.openMainWindow()
            },
            select: { [weak self] space in
                self?.openMainWindow()
                guard let app = self?.app else {
                    return
                }
                Task {
                    await app.switchSpace(to: space)
                }
            },
            snapshot: { [weak self] in
                guard let app = self?.app else {
                    return ([], "")
                }
                app.refreshSpaces()
                return (app.spaces, app.vaultPath)
            }
        )
    }

    private func resolvePresenter() -> CapturePanelController? {
        if let presenter {
            return presenter
        }
        guard let app else {
            return nil
        }
        let model = CapturePanelModel(context: { [weak app] in
            app?.captureContext
                ?? CaptureContext(phase: .loading, spaces: [], currentPath: "", client: nil)
        })
        model.onOpenApp = { [weak self] in
            self?.openMainWindow()
        }
        model.onPaperImported = { [weak app] id in
            app?.fetchPDFs(of: [id])
        }
        let created = CapturePanelController(model: model, refreshSpaces: { [weak app] in
            app?.refreshSpaces()
        })
        presenter = created
        return created
    }
}

struct MainWindowBridge: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            CaptureController.shared.mainWindowOpener = {
                openWindow(id: CaptureController.mainWindowID)
            }
        }
    }
}

extension View {
    func capturesMainWindowOpener() -> some View {
        modifier(MainWindowBridge())
    }
}

final class CaptureAppDelegate: NSObject, NSApplicationDelegate {
    private var isRelaunching = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        isRelaunching = AppRelocation.relaunchFromLegacyBundleIfNeeded()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isRelaunching else {
            return
        }
        CaptureController.shared.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        OpenEditors.shared.terminationReply { shouldTerminate in
            sender.reply(toApplicationShouldTerminate: shouldTerminate)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        CaptureController.shared.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, !sender.windows.contains(where: \.isMiniaturized) {
            CaptureController.shared.mainWindowOpener?()
        }
        return true
    }
}
