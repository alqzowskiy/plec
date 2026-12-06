import AppKit
import Foundation
import PluraCore
import Testing

@testable import Plura

@Suite(.serialized)
struct UpdateTests {
    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plura-update-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func packageOfRunningApp(in folder: URL) throws -> URL {
        let package = folder.appending(path: "Plura-macos-universal.zip")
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
        let executable = installed.appending(path: "Contents/MacOS/Plura")
        #expect(FileManager.default.isExecutableFile(atPath: executable.path(percentEncoded: false)))
        let helper = installed.appending(path: "Contents/Helpers/plura-mcp")
        #expect(FileManager.default.isExecutableFile(atPath: helper.path(percentEncoded: false)))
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
        let tampered = unpacked.appending(path: "Contents/Helpers/plura-mcp")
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
        let suite = "plura-update-tests-\(UUID().uuidString)"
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
