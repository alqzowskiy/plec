import AppKit
import Foundation

nonisolated enum UpdateInstallerFailure: LocalizedError {
    case unpackingFailed
    case packageHasNoApp
    case wrongApp
    case wrongVersion(found: String)
    case signatureInvalid

    var errorDescription: String? {
        switch self {
        case .unpackingFailed:
            String(localized: "The update could not be unpacked.")
        case .packageHasNoApp:
            String(localized: "The update does not contain Plura.")
        case .wrongApp:
            String(localized: "The update is not a build of this app.")
        case .wrongVersion(let found):
            String(localized: "The update contains version \(found), which is not the announced one.")
        case .signatureInvalid:
            String(localized: "The update is damaged: its code signature does not verify.")
        }
    }
}

nonisolated enum UpdateInstaller {
    static let appName = "Plura.app"

    static var runningAppURL: URL {
        Bundle.main.bundleURL
    }

    static var canReplaceRunningApp: Bool {
        let location = runningAppURL
        let isTranslocated = location.path(percentEncoded: false).contains("/AppTranslocation/")
        let parent = location.deletingLastPathComponent().path(percentEncoded: false)
        return !isTranslocated && location.pathExtension == "app"
            && FileManager.default.isWritableFile(atPath: parent)
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    static func unpack(packageAt package: URL, into folder: URL) throws -> URL {
        let unpacked = folder.appending(path: "unpacked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let status = try run(
            "/usr/bin/ditto",
            ["-x", "-k", package.path(percentEncoded: false), unpacked.path(percentEncoded: false)]
        )
        guard status == 0 else {
            throw UpdateInstallerFailure.unpackingFailed
        }
        let app = unpacked.appending(path: appName, directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: app.path(percentEncoded: false)) else {
            throw UpdateInstallerFailure.packageHasNoApp
        }
        return app
    }

    static func validate(appAt app: URL, expectedVersion: String, bundleIdentifier: String?) throws {
        guard let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier,
            identifier == bundleIdentifier
        else {
            throw UpdateInstallerFailure.wrongApp
        }
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard version == expectedVersion else {
            throw UpdateInstallerFailure.wrongVersion(found: version)
        }
        let status = try run(
            "/usr/bin/codesign",
            ["--verify", "--deep", "--strict", app.path(percentEncoded: false)]
        )
        guard status == 0 else {
            throw UpdateInstallerFailure.signatureInvalid
        }
    }

    static func replace(appAt destination: URL, with replacement: URL) throws -> URL {
        let installed = try FileManager.default.replaceItemAt(
            destination,
            withItemAt: replacement,
            backupItemName: nil,
            options: []
        )
        return installed ?? destination
    }

    static func install(packageAt package: URL, expectedVersion: String, workFolder: URL) throws -> URL {
        let unpacked = try unpack(packageAt: package, into: workFolder)
        try validate(
            appAt: unpacked,
            expectedVersion: expectedVersion,
            bundleIdentifier: Bundle.main.bundleIdentifier
        )
        let installed = try replace(appAt: runningAppURL, with: unpacked)
        try? FileManager.default.removeItem(at: workFolder)
        return installed
    }

    @MainActor
    static func relaunch(appAt app: URL) {
        let script =
            "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\""
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = ["-c", script, app.path(percentEncoded: false)]
        try? launcher.run()
        NSApplication.shared.terminate(nil)
    }
}
