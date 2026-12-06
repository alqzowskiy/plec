import AppKit
import PluraCore

@MainActor
protocol MenuBarInstalling: AnyObject {
    func install()
    func remove()
}

nonisolated enum CaptureMenuEntry: Equatable, Sendable {
    case newCapture
    case openApp
    case separator
    case header(String)
    case space(CaptureSpaceEntry)
    case quit

    static func entries(spaces: [Space], currentPath: String) -> [CaptureMenuEntry] {
        var entries: [CaptureMenuEntry] = [.newCapture, .openApp]
        let spaceEntries = CaptureSpaceEntry.entries(
            spaces: spaces,
            checkedPath: currentPath,
            keepsCheckedEnabled: true
        )
        if !spaceEntries.isEmpty {
            entries.append(.separator)
            entries.append(.header(CaptureStrings.Menu.spaces))
            entries.append(contentsOf: spaceEntries.map(CaptureMenuEntry.space))
        }
        entries.append(.separator)
        entries.append(.quit)
        return entries
    }
}

@MainActor
final class CaptureStatusItem: NSObject, NSMenuDelegate, MenuBarInstalling {
    struct Actions {
        var newCapture: () -> Void
        var openApp: () -> Void
        var select: (Space) -> Void
        var snapshot: () -> (spaces: [Space], currentPath: String)
    }

    static let autosaveName = "io.github.alqzowskiy.plura.capture"

    private let actions: Actions
    private var statusItem: NSStatusItem?

    init(actions: Actions) {
        self.actions = actions
        super.init()
    }

    var isInstalled: Bool {
        statusItem != nil
    }

    func install() {
        guard statusItem == nil else {
            statusItem?.isVisible = true
            return
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = Self.autosaveName
        item.isVisible = true
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "tray.and.arrow.down",
                accessibilityDescription: "Plura"
            )
            button.image?.isTemplate = true
            button.toolTip = "Plura"
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func remove() {
        guard let statusItem else {
            return
        }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let snapshot = actions.snapshot()
        populate(menu, spaces: snapshot.spaces, currentPath: snapshot.currentPath)
    }

    func makeMenu(spaces: [Space], currentPath: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        populate(menu, spaces: spaces, currentPath: currentPath)
        return menu
    }

    private func populate(_ menu: NSMenu, spaces: [Space], currentPath: String) {
        menu.removeAllItems()
        for entry in CaptureMenuEntry.entries(spaces: spaces, currentPath: currentPath) {
            switch entry {
            case .newCapture:
                menu.addItem(item(CaptureStrings.Menu.newCapture, #selector(newCapture)))
            case .openApp:
                menu.addItem(item(CaptureStrings.Menu.openPlura, #selector(openApp)))
            case .separator:
                menu.addItem(.separator())
            case .header(let title):
                menu.addItem(NSMenuItem.sectionHeader(title: title))
            case .space(let space):
                let spaceItem = item(space.space.name, #selector(selectSpace(_:)))
                spaceItem.state = space.isChecked ? .on : .off
                spaceItem.isEnabled = space.isEnabled
                spaceItem.representedObject = space.space.path
                menu.addItem(spaceItem)
            case .quit:
                let quit = NSMenuItem(
                    title: CaptureStrings.Menu.quit,
                    action: #selector(NSApplication.terminate(_:)),
                    keyEquivalent: "q"
                )
                quit.target = NSApp
                menu.addItem(quit)
            }
        }
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        return menuItem
    }

    @objc private func newCapture() {
        actions.newCapture()
    }

    @objc private func openApp() {
        actions.openApp()
    }

    @objc private func selectSpace(_ sender: NSMenuItem) {
        guard
            let path = sender.representedObject as? String,
            let space = actions.snapshot().spaces.first(where: { $0.path == path })
        else {
            return
        }
        actions.select(space)
    }
}
