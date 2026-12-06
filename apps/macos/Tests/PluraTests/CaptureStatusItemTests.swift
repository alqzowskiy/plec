import AppKit
import PluraCore
import Testing

@testable import Plura

@MainActor
private final class MenuProbe {
    var newCaptures = 0
    var opens = 0
    var selected: [Space] = []
    var spaces: [Space]
    var current: String

    init(spaces: [Space] = [CaptureSampleSpaces.thesis, CaptureSampleSpaces.reading, CaptureSampleSpaces.missing]) {
        self.spaces = spaces
        current = CaptureSampleSpaces.thesis.path
    }

    func statusItem() -> CaptureStatusItem {
        CaptureStatusItem(
            actions: CaptureStatusItem.Actions(
                newCapture: { self.newCaptures += 1 },
                openApp: { self.opens += 1 },
                select: { self.selected.append($0) },
                snapshot: { (self.spaces, self.current) }
            )
        )
    }
}

@Suite
@MainActor
struct CaptureStatusItemTests {
    @Test
    func theMenuListsCaptureOpenSpacesAndQuit() {
        let entries = CaptureMenuEntry.entries(
            spaces: [CaptureSampleSpaces.thesis, CaptureSampleSpaces.reading],
            currentPath: CaptureSampleSpaces.reading.path
        )
        #expect(entries.count == 8)
        #expect(entries[0] == .newCapture)
        #expect(entries[1] == .openApp)
        #expect(entries[2] == .separator)
        #expect(entries[3] == .header(CaptureStrings.Menu.spaces))
        guard case .space(let first) = entries[4], case .space(let second) = entries[5] else {
            Issue.record("expected two spaces")
            return
        }
        #expect(first.space == CaptureSampleSpaces.thesis)
        #expect(!first.isChecked)
        #expect(second.space == CaptureSampleSpaces.reading)
        #expect(second.isChecked)
        #expect(entries[6] == .separator)
        #expect(entries[7] == .quit)
    }

    @Test
    func theSpacesSectionIsLeftOutWhenThereAreNone() {
        let entries = CaptureMenuEntry.entries(spaces: [], currentPath: "")
        #expect(entries == [.newCapture, .openApp, .separator, .quit])
    }

    @Test
    func theBuiltMenuMarksTheCurrentSpaceAndDisablesMissingOnes() {
        let probe = MenuProbe()
        let menu = probe.statusItem().makeMenu(spaces: probe.spaces, currentPath: probe.current)
        let titles = menu.items.map(\.title)
        #expect(
            titles == [
                CaptureStrings.Menu.newCapture, CaptureStrings.Menu.openPlura, "",
                CaptureStrings.Menu.spaces, "Thesis", "Reading", "Old", "", CaptureStrings.Menu.quit,
            ]
        )
        let spaces = menu.items.filter { $0.representedObject is String }
        #expect(spaces.map(\.state) == [.on, .off, .off])
        #expect(spaces.map(\.isEnabled) == [true, true, false])
        #expect(menu.items[2].isSeparatorItem)
        #expect(menu.items[3].isSectionHeader)
        #expect(menu.items[7].isSeparatorItem)
    }

    @Test
    func quitUsesTheStandardShortcutAndTerminates() throws {
        let probe = MenuProbe()
        let menu = probe.statusItem().makeMenu(spaces: [], currentPath: "")
        let quit = try #require(menu.items.last)
        #expect(quit.keyEquivalent == "q")
        #expect(quit.action == #selector(NSApplication.terminate(_:)))
        #expect(quit.target === NSApp)
    }

    @Test
    func theItemsCallBackIntoTheApp() throws {
        let probe = MenuProbe()
        let statusItem = probe.statusItem()
        let menu = statusItem.makeMenu(spaces: probe.spaces, currentPath: probe.current)
        defer {
            withExtendedLifetime(statusItem) {}
        }
        let capture = try #require(menu.items.first { $0.title == CaptureStrings.Menu.newCapture })
        let open = try #require(menu.items.first { $0.title == CaptureStrings.Menu.openPlura })
        let reading = try #require(menu.items.first { $0.title == "Reading" })
        for item in [capture, open, reading] {
            let action = try #require(item.action)
            #expect(NSApp.sendAction(action, to: item.target, from: item))
        }
        #expect(probe.newCaptures == 1)
        #expect(probe.opens == 1)
        #expect(probe.selected == [CaptureSampleSpaces.reading])
    }

    @Test
    func theMenuIsRebuiltFromTheCurrentSpacesEachTimeItOpens() {
        let probe = MenuProbe(spaces: [CaptureSampleSpaces.thesis])
        let statusItem = probe.statusItem()
        let menu = NSMenu()
        statusItem.menuNeedsUpdate(menu)
        #expect(menu.items.filter { $0.representedObject is String }.count == 1)
        probe.spaces = [CaptureSampleSpaces.thesis, CaptureSampleSpaces.reading]
        probe.current = CaptureSampleSpaces.reading.path
        statusItem.menuNeedsUpdate(menu)
        let spaces = menu.items.filter { $0.representedObject is String }
        #expect(spaces.map(\.title) == ["Thesis", "Reading"])
        #expect(spaces.map(\.state) == [.off, .on])
    }

    @Test
    func buildingAMenuDoesNotPutAnythingInTheMenuBar() {
        let probe = MenuProbe()
        let statusItem = probe.statusItem()
        _ = statusItem.makeMenu(spaces: probe.spaces, currentPath: probe.current)
        #expect(!statusItem.isInstalled)
    }
}
