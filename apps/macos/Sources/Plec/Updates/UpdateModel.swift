import AppKit
import Foundation
import Observation
import PlecCore

nonisolated enum UpdatePreferences {
    static let checksAutomaticallyKey = "checksForUpdatesAutomatically"
    static let lastCheckKey = "lastUpdateCheck"
    static let lastRunVersionKey = "lastRunVersion"
    static let completedOnboardingKey = "completedOnboarding"
    static let checkInterval: TimeInterval = 24 * 60 * 60
}

@Observable
final class UpdateModel {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case downloading(ReleaseInfo)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    var isSheetPresented = false
    var checksAutomatically: Bool {
        didSet {
            defaults.set(checksAutomatically, forKey: UpdatePreferences.checksAutomaticallyKey)
        }
    }

    private let defaults: UserDefaults
    private let relaunch: @MainActor (URL) -> Void

    init(
        defaults: UserDefaults = .standard,
        relaunch: @escaping @MainActor (URL) -> Void = UpdateInstaller.relaunchAfterUpdate(appAt:)
    ) {
        self.defaults = defaults
        self.relaunch = relaunch
        defaults.register(defaults: [UpdatePreferences.checksAutomaticallyKey: true])
        checksAutomatically = defaults.bool(forKey: UpdatePreferences.checksAutomaticallyKey)
    }

    var currentVersion: String {
        coreVersion()
    }

    var availableRelease: ReleaseInfo? {
        switch phase {
        case .available(let release), .downloading(let release): release
        default: nil
        }
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading: true
        default: false
        }
    }

    func checkAutomaticallyIfDue() async {
        guard checksAutomatically, !AppEnvironment.isRunningTests else {
            return
        }
        let lastCheck = defaults.object(forKey: UpdatePreferences.lastCheckKey) as? Date
        if let lastCheck, Date.now.timeIntervalSince(lastCheck) < UpdatePreferences.checkInterval {
            return
        }
        await check(presentingResult: false)
    }

    func checkNow() async {
        isSheetPresented = true
        await check(presentingResult: true)
    }

    private func check(presentingResult: Bool) async {
        guard !isBusy else {
            return
        }
        phase = .checking
        do {
            let release = try await Task.detached(priority: .utility) {
                try checkForUpdate()
            }.value
            defaults.set(Date.now, forKey: UpdatePreferences.lastCheckKey)
            if let release {
                phase = .available(release)
                isSheetPresented = true
            } else {
                phase = .upToDate
            }
        } catch {
            phase = presentingResult ? .failed(describe(error)) : .idle
        }
    }

    func install() async {
        guard case .available(let release) = phase else {
            return
        }
        guard release.packageUrl != nil, release.packageChecksum != nil,
            UpdateInstaller.canReplaceRunningApp
        else {
            openReleasePage()
            return
        }
        phase = .downloading(release)
        do {
            let installed = try await Task.detached(priority: .userInitiated) {
                let folder = FileManager.default.temporaryDirectory
                    .appending(path: "plec-update-\(UUID().uuidString)", directoryHint: .isDirectory)
                let package = try downloadUpdate(
                    release: release,
                    folder: folder.path(percentEncoded: false)
                )
                return try UpdateInstaller.install(
                    packageAt: URL(fileURLWithPath: package),
                    expectedVersion: release.version,
                    workFolder: folder
                )
            }.value
            finishInstalling(at: installed)
        } catch {
            phase = .failed(describe(error))
        }
    }

    func finishInstalling(at installed: URL) {
        isSheetPresented = false
        relaunch(installed)
    }

    func openReleasePage() {
        if let release = availableRelease, let page = URL(string: release.pageUrl) {
            NSWorkspace.shared.open(page)
        }
    }

    func dismiss() {
        isSheetPresented = false
        if case .failed = phase {
            phase = .idle
        }
        if case .upToDate = phase {
            phase = .idle
        }
    }
}
