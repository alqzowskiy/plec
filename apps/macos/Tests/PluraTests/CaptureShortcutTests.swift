import AppKit
import Carbon.HIToolbox
import Foundation
import Testing

@testable import Plura

@MainActor
final class FakeHotKeys: HotKeyRegistering {
    private(set) var registered: CaptureShortcut?
    private(set) var registrations: [CaptureShortcut] = []
    private(set) var unregisterCount = 0
    private(set) var press: (@MainActor () -> Void)?
    var failures: [CaptureShortcut: HotKeyError] = [:]

    func register(_ shortcut: CaptureShortcut, onPress: @escaping @MainActor () -> Void) throws(HotKeyError) {
        if let failure = failures[shortcut] {
            throw failure
        }
        registered = shortcut
        registrations.append(shortcut)
        press = onPress
    }

    func unregister() {
        registered = nil
        press = nil
        unregisterCount += 1
    }
}

@MainActor
final class FakeMenuBar: MenuBarInstalling {
    private(set) var installCount = 0
    private(set) var removeCount = 0
    private(set) var isInstalled = false

    func install() {
        installCount += 1
        isInstalled = true
    }

    func remove() {
        removeCount += 1
        isInstalled = false
    }
}

struct ScratchDefaults {
    let suite: String
    let defaults: UserDefaults

    init() {
        suite = "plura-capture-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
    }
}

@Suite
struct CaptureShortcutTests {
    private let command = CaptureShortcut.Modifiers.command
    private let shift = CaptureShortcut.Modifiers.shift
    private let option = CaptureShortcut.Modifiers.option
    private let control = CaptureShortcut.Modifiers.control

    @Test
    func theDefaultShortcutIsOptionSpace() {
        let standard = CaptureShortcut.standard
        #expect(standard.keyCode == kVK_Space)
        #expect(standard.modifiers == [.option])
        #expect(standard.displayString == "\u{2325}Space")
        #expect(standard.carbonModifiers == UInt32(optionKey))
        #expect(standard.isValid)
    }

    @Test
    func modifiersAreShownInTheSystemOrder() {
        let all = CaptureShortcut(keyCode: kVK_F5, modifiers: [command, shift, option, control])
        #expect(all.displayString == "\u{2303}\u{2325}\u{21E7}\u{2318}F5")
        #expect(all.carbonModifiers == UInt32(cmdKey | shiftKey | optionKey | controlKey))
        let arrow = CaptureShortcut(keyCode: kVK_RightArrow, modifiers: [command, option])
        #expect(arrow.displayString == "\u{2325}\u{2318}\u{2192}")
    }

    @Test
    func lettersAreShownAsCapitals() {
        let name = CaptureShortcut.keyName(for: kVK_ANSI_K)
        #expect(name.count == 1)
        #expect(name == name.uppercased())
    }

    nonisolated static let accepted: [CaptureShortcut] = [
        CaptureShortcut(keyCode: kVK_Space, modifiers: [.option]),
        CaptureShortcut(keyCode: kVK_Space, modifiers: [.control]),
        CaptureShortcut(keyCode: kVK_ANSI_K, modifiers: [.command, .shift]),
        CaptureShortcut(keyCode: kVK_F13, modifiers: [.command]),
        CaptureShortcut(keyCode: kVK_Return, modifiers: [.control, .option]),
    ]

    nonisolated static let refused: [CaptureShortcut] = [
        CaptureShortcut(keyCode: kVK_Space, modifiers: []),
        CaptureShortcut(keyCode: kVK_ANSI_K, modifiers: []),
        CaptureShortcut(keyCode: kVK_F5, modifiers: []),
        CaptureShortcut(keyCode: kVK_ANSI_K, modifiers: [.shift]),
    ]

    @Test(arguments: accepted)
    func combinationsWithAModifierAreAccepted(shortcut: CaptureShortcut) {
        #expect(shortcut.isValid)
    }

    @Test(arguments: refused)
    func combinationsWithoutACommandOptionOrControlAreRefused(shortcut: CaptureShortcut) {
        #expect(!shortcut.isValid)
        #expect(throws: CaptureShortcut.Problem.missingModifier) {
            try shortcut.validate()
        }
    }

    @Test
    func modifierKeysAndUnknownKeysAreRefused() {
        let modifierOnly = CaptureShortcut(keyCode: kVK_Option, modifiers: [.command])
        #expect(throws: CaptureShortcut.Problem.modifierKey) {
            try modifierOnly.validate()
        }
        let outOfRange = CaptureShortcut(keyCode: 500, modifiers: [.command])
        #expect(throws: CaptureShortcut.Problem.unknownKey) {
            try outOfRange.validate()
        }
        let negative = CaptureShortcut(keyCode: -1, modifiers: [.command])
        #expect(!negative.isValid)
    }

    @Test
    func refusalsExplainThemselves() {
        #expect(CaptureShortcut.Problem.missingModifier.message == CaptureStrings.Settings.needsModifier)
        #expect(CaptureShortcut.Problem.modifierKey.message == CaptureStrings.Settings.needsKey)
    }

    @Test
    func aKeyDownEventBecomesAShortcut() throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command, .shift],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "k",
                charactersIgnoringModifiers: "k",
                isARepeat: false,
                keyCode: UInt16(kVK_ANSI_K)
            )
        )
        let shortcut = try #require(CaptureShortcut(event: event))
        #expect(shortcut == CaptureShortcut(keyCode: kVK_ANSI_K, modifiers: [.command, .shift]))
    }

    @Test
    func capsLockAndFunctionFlagsAreNotPartOfTheShortcut() throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.option, .capsLock, .function],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: UInt16(kVK_Space)
            )
        )
        #expect(CaptureShortcut(event: event) == .standard)
    }

    @Test
    func theShortcutRoundTripsThroughUserDefaults() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let store = CaptureShortcutStore(defaults: scratch.defaults)
        #expect(store.shortcut == .standard)
        #expect(store.isEnabled)

        let chosen = CaptureShortcut(keyCode: kVK_ANSI_K, modifiers: [.command, .shift])
        store.shortcut = chosen
        store.isEnabled = false

        let reloaded = CaptureShortcutStore(defaults: scratch.defaults)
        #expect(reloaded.shortcut == chosen)
        #expect(!reloaded.isEnabled)
        #expect(scratch.defaults.integer(forKey: CaptureShortcutStore.keyCodeKey) == kVK_ANSI_K)
        #expect(
            scratch.defaults.integer(forKey: CaptureShortcutStore.modifiersKey)
                == CaptureShortcut.Modifiers([.command, .shift]).rawValue
        )
    }

    @Test
    func invalidStoredValuesFallBackToTheDefault() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let store = CaptureShortcutStore(defaults: scratch.defaults)
        scratch.defaults.set(kVK_ANSI_K, forKey: CaptureShortcutStore.keyCodeKey)
        scratch.defaults.set(0, forKey: CaptureShortcutStore.modifiersKey)
        #expect(store.shortcut == .standard)
        scratch.defaults.set("space", forKey: CaptureShortcutStore.keyCodeKey)
        #expect(store.shortcut == .standard)
        scratch.defaults.set(900, forKey: CaptureShortcutStore.keyCodeKey)
        scratch.defaults.set(CaptureShortcut.Modifiers.command.rawValue, forKey: CaptureShortcutStore.modifiersKey)
        #expect(store.shortcut == .standard)
    }

    @Test
    func unknownModifierBitsAreDroppedWhenLoading() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        scratch.defaults.set(kVK_Space, forKey: CaptureShortcutStore.keyCodeKey)
        scratch.defaults.set(CaptureShortcut.Modifiers.option.rawValue | (1 << 20), forKey: CaptureShortcutStore.modifiersKey)
        #expect(CaptureShortcutStore(defaults: scratch.defaults).shortcut == .standard)
    }
}

@Suite
@MainActor
struct CaptureControllerTests {
    private func makeController(
        _ scratch: ScratchDefaults,
        hotKeys: FakeHotKeys = FakeHotKeys(),
        menuBar: FakeMenuBar? = nil,
        isLive: Bool = true
    ) -> CaptureController {
        CaptureController(defaults: scratch.defaults, hotKeys: hotKeys, menuBar: menuBar, isLive: isLive)
    }

    @Test
    func startingRegistersTheStoredShortcutOnce() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        #expect(hotKeys.registered == nil)
        controller.start()
        controller.start()
        #expect(hotKeys.registered == .standard)
        #expect(hotKeys.registrations == [.standard])
        #expect(controller.failureMessage == nil)
    }

    @Test
    func underTestsNothingIsRegisteredByDefault() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let menuBar = FakeMenuBar()
        let controller = CaptureController(defaults: scratch.defaults, hotKeys: hotKeys, menuBar: menuBar)
        controller.start()
        #expect(hotKeys.registered == nil)
        #expect(hotKeys.registrations.isEmpty)
        #expect(menuBar.installCount == 0)
        #expect(AppEnvironment.isRunningTests)
    }

    @Test
    func aDisabledShortcutIsNotRegistered() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        CaptureShortcutStore(defaults: scratch.defaults).isEnabled = false
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        #expect(!controller.isEnabled)
        #expect(hotKeys.registered == nil)
    }

    @Test
    func togglingTheSettingRegistersAndUnregistersAndPersists() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        controller.setEnabled(false)
        #expect(hotKeys.registered == nil)
        #expect(!CaptureShortcutStore(defaults: scratch.defaults).isEnabled)
        controller.setEnabled(true)
        #expect(hotKeys.registered == .standard)
        #expect(CaptureShortcutStore(defaults: scratch.defaults).isEnabled)
    }

    @Test
    func aNewShortcutIsRegisteredAndStored() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        let chosen = CaptureShortcut(keyCode: kVK_ANSI_K, modifiers: [.command, .option])
        #expect(controller.setShortcut(chosen))
        #expect(controller.shortcut == chosen)
        #expect(hotKeys.registered == chosen)
        #expect(CaptureShortcutStore(defaults: scratch.defaults).shortcut == chosen)
        #expect(controller.failureMessage == nil)
    }

    @Test
    func aShortcutWithoutAModifierIsRefusedAndNothingChanges() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        let bare = CaptureShortcut(keyCode: kVK_ANSI_K, modifiers: [])
        #expect(!controller.setShortcut(bare))
        #expect(controller.shortcut == .standard)
        #expect(hotKeys.registered == .standard)
        #expect(hotKeys.registrations == [.standard])
        #expect(CaptureShortcutStore(defaults: scratch.defaults).shortcut == .standard)
    }

    @Test
    func aShortcutOwnedByAnotherAppKeepsTheOldOneAndExplainsWhy() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let taken = CaptureShortcut(keyCode: kVK_Space, modifiers: [.command])
        hotKeys.failures[taken] = .taken
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()

        #expect(!controller.setShortcut(taken))
        #expect(controller.shortcut == .standard)
        #expect(hotKeys.registered == .standard)
        #expect(CaptureShortcutStore(defaults: scratch.defaults).shortcut == .standard)
        #expect(controller.registrationFailure == .taken)
        #expect(controller.failureMessage == CaptureStrings.Settings.taken("\u{2318}Space"))
        #expect(controller.failureMessage?.contains("\u{2318}Space") == true)

        let free = CaptureShortcut(keyCode: kVK_Space, modifiers: [.control, .option])
        #expect(controller.setShortcut(free))
        #expect(controller.failureMessage == nil)
        #expect(hotKeys.registered == free)
    }

    @Test
    func anOtherFailureNamesTheErrorCode() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        hotKeys.failures[.standard] = .failed(-50)
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        #expect(controller.registrationFailure == .failed(-50))
        #expect(controller.failureMessage == CaptureStrings.Settings.failed("\u{2325}Space", code: -50))
        #expect(controller.failureMessage?.contains("-50") == true)
    }

    @Test
    func aShortcutThatWasTakenAtLaunchIsRetriedWhenChosenAgain() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        hotKeys.failures[.standard] = .taken
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        #expect(hotKeys.registered == nil)
        #expect(controller.failureMessage != nil)

        hotKeys.failures = [:]
        #expect(controller.setShortcut(.standard))
        #expect(hotKeys.registered == .standard)
        #expect(controller.failureMessage == nil)
    }

    @Test
    func resettingGoesBackToOptionSpace() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        controller.setShortcut(CaptureShortcut(keyCode: kVK_ANSI_K, modifiers: [.command]))
        controller.resetShortcut()
        #expect(controller.shortcut == .standard)
        #expect(hotKeys.registered == .standard)
    }

    @Test
    func changingTheShortcutWhileDisabledOnlyStoresIt() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        controller.setEnabled(false)
        let chosen = CaptureShortcut(keyCode: kVK_ANSI_J, modifiers: [.control])
        #expect(controller.setShortcut(chosen))
        #expect(hotKeys.registered == nil)
        controller.setEnabled(true)
        #expect(hotKeys.registered == chosen)
    }

    @Test
    func stoppingReleasesTheShortcut() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        controller.stop()
        #expect(hotKeys.registered == nil)
    }

    @Test
    func theMenuBarItemIsInstalledOnStartByDefault() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let menuBar = FakeMenuBar()
        let controller = makeController(scratch, menuBar: menuBar)
        #expect(controller.showsMenuBarItem)
        #expect(menuBar.installCount == 0)
        controller.start()
        #expect(menuBar.isInstalled)
        #expect(menuBar.installCount == 1)
    }

    @Test
    func aHiddenMenuBarItemStaysHiddenAcrossLaunches() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        CaptureShortcutStore(defaults: scratch.defaults).showsMenuBarItem = false
        let menuBar = FakeMenuBar()
        let controller = makeController(scratch, menuBar: menuBar)
        controller.start()
        #expect(!controller.showsMenuBarItem)
        #expect(!menuBar.isInstalled)
        #expect(menuBar.installCount == 0)
    }

    @Test
    func theSettingShowsAndHidesTheMenuBarItemAndPersists() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let menuBar = FakeMenuBar()
        let controller = makeController(scratch, menuBar: menuBar)
        controller.start()
        controller.setShowsMenuBarItem(false)
        #expect(!menuBar.isInstalled)
        #expect(!CaptureShortcutStore(defaults: scratch.defaults).showsMenuBarItem)
        controller.setShowsMenuBarItem(true)
        #expect(menuBar.isInstalled)
        #expect(CaptureShortcutStore(defaults: scratch.defaults).showsMenuBarItem)
    }

    @Test
    func theMenuBarSettingDoesNothingBeforeLaunch() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let menuBar = FakeMenuBar()
        let controller = makeController(scratch, menuBar: menuBar, isLive: false)
        controller.start()
        controller.setShowsMenuBarItem(false)
        controller.setShowsMenuBarItem(true)
        #expect(menuBar.installCount == 0)
        #expect(menuBar.removeCount == 0)
    }

    @Test
    func pressingTheShortcutNeverOpensAWindowUnderTests() {
        let scratch = ScratchDefaults()
        defer {
            scratch.remove()
        }
        let hotKeys = FakeHotKeys()
        let controller = makeController(scratch, hotKeys: hotKeys)
        controller.start()
        hotKeys.press?()
        #expect(!NSApp.windows.contains { $0 is CapturePanel })
    }
}
