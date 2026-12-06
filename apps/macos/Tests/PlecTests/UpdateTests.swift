import AppKit
import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite(.serialized)
struct UpdateTests {
    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plec-update-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func packageOfRunningApp(in folder: URL) throws -> URL {
        let package = folder.appending(path: "Plec-macos-universal.zip")
        let status = try UpdateInstaller.run(
            "/usr/bin/ditto",
            [
                "-c", "-k", "--keepParent",
                Bundle.main.bundleURL.path(percentEncoded: false),
                package.path(percentEncoded: false),
            ]
        )
        #expect(status == 0)
        return package
    }

    @Test
    func appVersionMatchesTheCoreVersion() {
        let bundled = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        #expect(bundled == coreVersion())
    }

    @Test
    func packageIsUnpackedValidatedAndSwappedIn() throws {
        let folder = try scratchFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let package = try packageOfRunningApp(in: folder)
        let unpacked = try UpdateInstaller.unpack(packageAt: package, into: folder)
        #expect(unpacked.lastPathComponent == UpdateInstaller.appName)
        try UpdateInstaller.validate(
            appAt: unpacked,
            expectedVersion: coreVersion(),
            bundleIdentifier: Bundle.main.bundleIdentifier
        )

        let installedFolder = folder.appending(path: "Installed", directoryHint: .isDirectory)
        let outdated = installedFolder.appending(path: UpdateInstaller.appName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outdated, withIntermediateDirectories: true)
        let leftover = outdated.appending(path: "outdated-marker")
        try Data("old".utf8).write(to: leftover)

        let installed = try UpdateInstaller.replace(appAt: outdated, with: unpacked)
        #expect(installed.lastPathComponent == UpdateInstaller.appName)
        #expect(!FileManager.default.fileExists(atPath: leftover.path(percentEncoded: false)))
        let executable = installed.appending(path: "Contents/MacOS/Plec")
        #expect(FileManager.default.isExecutableFile(atPath: executable.path(percentEncoded: false)))
        let helper = installed.appending(path: "Contents/Helpers/plec-mcp")
        #expect(FileManager.default.isExecutableFile(atPath: helper.path(percentEncoded: false)))
    }

    @Test
    func anInstalledBundleTakesTheCurrentNameWhenItIsFree() {
        let folder = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let current = folder.appending(path: UpdateInstaller.appName, directoryHint: .isDirectory)
        let legacy = folder.appending(path: AppRelocation.legacyAppName, directoryHint: .isDirectory)
        let copy = folder.appending(path: "Plec 2.app", directoryHint: .isDirectory)
        let nothingTaken: (URL) -> Bool = { _ in false }
        let currentTaken: (URL) -> Bool = { $0.lastPathComponent == UpdateInstaller.appName }

        #expect(AppRelocation.settledLocation(of: current, isTaken: nothingTaken) == nil)
        #expect(AppRelocation.settledLocation(of: legacy, isTaken: nothingTaken) == current)
        #expect(AppRelocation.settledLocation(of: copy, isTaken: nothingTaken) == current)
        #expect(AppRelocation.settledLocation(of: legacy, isTaken: currentTaken) == nil)
        #expect(AppRelocation.settledLocation(of: copy, isTaken: currentTaken) == nil)
        let notABundle = folder.appending(path: "Plura", directoryHint: .isDirectory)
        #expect(AppRelocation.settledLocation(of: notABundle, isTaken: nothingTaken) == nil)
    }

    @Test
    func onlyABundleNamedLikeTheOldAppMovesAtLaunch() {
        let folder = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let current = folder.appending(path: UpdateInstaller.appName, directoryHint: .isDirectory)
        let legacy = folder.appending(path: AppRelocation.legacyAppName, directoryHint: .isDirectory)
        let nothingTaken: (URL) -> Bool = { _ in false }
        let currentTaken: (URL) -> Bool = { $0.lastPathComponent == UpdateInstaller.appName }
        let translocated = URL(
            fileURLWithPath: "/private/var/folders/xy/T/AppTranslocation/0A1B2C/d/Plura.app",
            isDirectory: true
        )

        #expect(AppRelocation.locationAtLaunch(of: legacy, parentIsWritable: true, isTaken: nothingTaken) == current)
        #expect(AppRelocation.locationAtLaunch(of: legacy, parentIsWritable: false, isTaken: nothingTaken) == nil)
        #expect(AppRelocation.locationAtLaunch(of: legacy, parentIsWritable: true, isTaken: currentTaken) == nil)
        #expect(AppRelocation.locationAtLaunch(of: translocated, parentIsWritable: true, isTaken: nothingTaken) == nil)
        #expect(AppRelocation.locationAtLaunch(of: current, parentIsWritable: true, isTaken: nothingTaken) == nil)
        let copy = folder.appending(path: "Plec 2.app", directoryHint: .isDirectory)
        #expect(AppRelocation.locationAtLaunch(of: copy, parentIsWritable: true, isTaken: nothingTaken) == nil)
        #expect(Bundle.main.bundleURL.lastPathComponent == UpdateInstaller.appName)
        #expect(
            AppRelocation.locationAtLaunch(
                of: Bundle.main.bundleURL,
                parentIsWritable: true,
                isTaken: nothingTaken
            ) == nil
        )
        #expect(!AppRelocation.relaunchFromLegacyBundleIfNeeded())
    }

    @Test
    func anUpdateInstalledUnderTheOldNameIsRenamedNextToIt() throws {
        let folder = try scratchFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let package = try packageOfRunningApp(in: folder)
        let installedFolder = folder.appending(path: "Installed", directoryHint: .isDirectory)
        let legacy = installedFolder.appending(path: AppRelocation.legacyAppName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)

        let unpacked = try UpdateInstaller.unpack(packageAt: package, into: folder.appending(path: "first"))
        let installed = try UpdateInstaller.replace(appAt: legacy, with: unpacked)
        #expect(installed.lastPathComponent == AppRelocation.legacyAppName)
        let settled = AppRelocation.settle(installed)
        #expect(settled.lastPathComponent == UpdateInstaller.appName)
        #expect(!AppRelocation.exists(legacy))
        #expect(AppRelocation.exists(settled.appending(path: "Contents/MacOS/Plec")))

        let second = installedFolder.appending(path: AppRelocation.legacyAppName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        #expect(AppRelocation.settle(second) == second)
        #expect(AppRelocation.exists(second))
        #expect(AppRelocation.settle(settled) == settled)
    }

    @Test
    func theAppKeepsAValidSignatureUnderTheOldBundleName() throws {
        let folder = try scratchFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let staged = folder.appending(path: "legacy", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let renamed = staged.appending(path: AppRelocation.legacyAppName, directoryHint: .isDirectory)
        #expect(
            try UpdateInstaller.run(
                "/usr/bin/ditto",
                [Bundle.main.bundleURL.path(percentEncoded: false), renamed.path(percentEncoded: false)]
            ) == 0
        )
        let package = folder.appending(path: "Plura-macos-universal.zip")
        #expect(
            try UpdateInstaller.run(
                "/usr/bin/ditto",
                ["-c", "-k", "--keepParent", renamed.path(percentEncoded: false), package.path(percentEncoded: false)]
            ) == 0
        )
        let unpacked = folder.appending(path: "unpacked-legacy", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        #expect(
            try UpdateInstaller.run(
                "/usr/bin/ditto",
                ["-x", "-k", package.path(percentEncoded: false), unpacked.path(percentEncoded: false)]
            ) == 0
        )
        let legacyApp = unpacked.appending(path: AppRelocation.legacyAppName, directoryHint: .isDirectory)
        try UpdateInstaller.validate(
            appAt: legacyApp,
            expectedVersion: coreVersion(),
            bundleIdentifier: Bundle.main.bundleIdentifier
        )
        #expect(Bundle.main.bundleIdentifier == "io.github.alqzowskiy.plura")
    }

    @Test
    func unexpectedPackagesAreRejected() throws {
        let folder = try scratchFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let package = try packageOfRunningApp(in: folder)
        let unpacked = try UpdateInstaller.unpack(packageAt: package, into: folder)
        #expect(throws: UpdateInstallerFailure.self) {
            try UpdateInstaller.validate(
                appAt: unpacked,
                expectedVersion: "99.0.0",
                bundleIdentifier: Bundle.main.bundleIdentifier
            )
        }
        #expect(throws: UpdateInstallerFailure.self) {
            try UpdateInstaller.validate(
                appAt: unpacked,
                expectedVersion: coreVersion(),
                bundleIdentifier: "com.example.other"
            )
        }
        let tampered = unpacked.appending(path: "Contents/Helpers/plec-mcp")
        try Data("not the real helper".utf8).write(to: tampered)
        #expect(throws: UpdateInstallerFailure.self) {
            try UpdateInstaller.validate(
                appAt: unpacked,
                expectedVersion: coreVersion(),
                bundleIdentifier: Bundle.main.bundleIdentifier
            )
        }

        let notAnArchive = folder.appending(path: "broken.zip")
        try Data("plain text".utf8).write(to: notAnArchive)
        let emptyFolder = folder.appending(path: "empty", directoryHint: .isDirectory)
        #expect(throws: (any Error).self) {
            try UpdateInstaller.unpack(packageAt: notAnArchive, into: emptyFolder)
        }
    }

    @Test
    func updatePreferenceIsRememberedAndDefaultsToOn() throws {
        let suite = "plec-update-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
        }
        let first = UpdateModel(defaults: defaults)
        #expect(first.checksAutomatically)
        first.checksAutomatically = false
        #expect(!UpdateModel(defaults: defaults).checksAutomatically)
        #expect(first.currentVersion == coreVersion())
        #expect(first.availableRelease == nil)
    }

    @Test
    func changelogResourcesShipInBothLanguages() {
        #expect(BundledChangelog.resourceName(forLanguage: "ru") == "CHANGELOG.ru")
        #expect(BundledChangelog.resourceName(forLanguage: "en") == "CHANGELOG")
        #expect(BundledChangelog.resourceName(forLanguage: nil) == "CHANGELOG")
        for name in ["CHANGELOG", "CHANGELOG.ru"] {
            #expect(Bundle.main.url(forResource: name, withExtension: "md") != nil)
        }
        #expect(
            BundledChangelog.releases(language: "ru").map(\.version)
                == BundledChangelog.releases(language: "en").map(\.version)
        )
    }

    @Test
    func onboardingHasATitleAndTextForEveryPage() {
        #expect(OnboardingPage.allCases.count == 6)
        for page in OnboardingPage.allCases {
            #expect(!page.title.isEmpty)
            #expect(page.message.count > 40)
        }
        for brand in AgentBrand.allCases {
            #expect(NSImage(named: brand.imageName) != nil, "\(brand.name)")
        }
    }
}
