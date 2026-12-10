import AppKit
import Foundation
import PlecCore
import SwiftUI
import Testing

@testable import Plec

private final class QuitRequestProbe: NSObject, NSApplicationDelegate {
    var requests = 0
    var decide: @MainActor (NSApplication) -> NSApplication.TerminateReply = { _ in .terminateCancel }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        requests += 1
        return decide(sender)
    }
}

nonisolated private final class QuitWatchdog: @unchecked Sendable {
    private var isSettled = false
    private(set) var didFire = false

    @MainActor
    func settle() -> Bool {
        guard !isSettled else {
            return false
        }
        isSettled = true
        return true
    }

    func arm(after seconds: Double) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated {
                    if self.settle() {
                        self.didFire = true
                        NSApp.reply(toApplicationShouldTerminate: false)
                    }
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
}

private final class RelaunchLog {
    weak var updates: UpdateModel?
    var relaunched: [URL] = []
    var sheetWasPresented: [Bool] = []
}

@Suite(.serialized)
struct UpdateRelaunchTests {
    private static var scratchDefaults: UserDefaults {
        UserDefaults(suiteName: "plec-update-relaunch-tests") ?? .standard
    }

    private func waitUntil(_ timeout: Duration = .seconds(8), _ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func withProbe(_ probe: QuitRequestProbe, _ body: () async throws -> Void) async rethrows {
        let original = NSApp.delegate
        NSApp.delegate = probe
        defer {
            NSApp.delegate = original
        }
        try await body()
    }

    @Test
    func installingClosesTheUpdateSheetBeforeRelaunching() {
        let log = RelaunchLog()
        let updates = UpdateModel(defaults: Self.scratchDefaults) { installed in
            log.relaunched.append(installed)
            log.sheetWasPresented.append(log.updates?.isSheetPresented ?? true)
        }
        log.updates = updates
        updates.isSheetPresented = true
        let installed = URL(fileURLWithPath: "/Applications/Plec.app", isDirectory: true)

        updates.finishInstalling(at: installed)

        #expect(log.relaunched == [installed])
        #expect(log.sheetWasPresented == [false])
        #expect(!updates.isSheetPresented)
    }

    @Test
    func quittingForAnUpdateIsNotSwallowedByAnOpenSheet() async {
        let host = SnapshotWindow(
            size: CGSize(width: 480, height: 320),
            appearance: .aqua,
            content: Text(verbatim: "Plec")
        )
        defer {
            host.close()
        }
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        TestWindowConcealer.conceal(sheet)
        host.window.beginSheet(sheet, completionHandler: nil)
        await waitUntil { host.window.attachedSheet != nil }
        #expect(host.window.attachedSheet === sheet)

        let probe = QuitRequestProbe()
        await withProbe(probe) {
            UpdateInstaller.quitForUpdate()
            await waitUntil(.seconds(3)) { probe.requests > 0 }
        }

        #expect(probe.requests == 1)
        #expect(host.window.attachedSheet == nil)
    }

    @Test
    func quittingForAnUpdateStillSavesTheTitleBeingTyped() async throws {
        let space = try await TestSpace.make()
        defer {
            space.remove()
        }
        let registry = OpenEditors()
        let note = try await space.create(title: "Draft", body: "")
        let editor = ObjectEditorModel(objectID: note.id, client: space.client, registry: registry)
        await editor.load()
        editor.title = "Renamed a moment before updating"
        #expect(registry.hasUnsavedWork)

        let log = QuitLog()
        let watchdog = QuitWatchdog()
        let probe = QuitRequestProbe()
        probe.decide = { sender in
            let reply = registry.terminationReply { shouldTerminate in
                log.answers.append(shouldTerminate)
                if watchdog.settle() {
                    sender.reply(toApplicationShouldTerminate: false)
                }
            }
            guard reply == .terminateLater else {
                log.messages.append("answered at once")
                return .terminateCancel
            }
            return reply
        }
        await withProbe(probe) {
            watchdog.arm(after: 4)
            UpdateInstaller.quitForUpdate()
            await waitUntil { !log.answers.isEmpty }
        }

        #expect(probe.requests == 1)
        #expect(!watchdog.didFire)
        #expect(log.messages.isEmpty)
        #expect(log.answers == [true])
        #expect(try await space.object(note.id).title == "Renamed a moment before updating")
    }
}
