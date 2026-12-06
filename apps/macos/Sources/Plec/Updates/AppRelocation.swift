import Foundation

nonisolated enum AppRelocation {
    static let legacyAppName = "Plura.app"

    static func isTranslocated(_ bundle: URL) -> Bool {
        bundle.path(percentEncoded: false).contains("/AppTranslocation/")
    }

    static func settledLocation(of bundle: URL, isTaken: (URL) -> Bool) -> URL? {
        guard bundle.pathExtension == "app", bundle.lastPathComponent != UpdateInstaller.appName else {
            return nil
        }
        let settled = bundle.deletingLastPathComponent()
            .appending(path: UpdateInstaller.appName, directoryHint: .isDirectory)
        return isTaken(settled) ? nil : settled
    }

    static func locationAtLaunch(of bundle: URL, parentIsWritable: Bool, isTaken: (URL) -> Bool) -> URL? {
        guard bundle.lastPathComponent == legacyAppName, parentIsWritable, !isTranslocated(bundle) else {
            return nil
        }
        return settledLocation(of: bundle, isTaken: isTaken)
    }

    static func exists(_ location: URL) -> Bool {
        FileManager.default.fileExists(atPath: location.path(percentEncoded: false))
    }

    static func move(_ bundle: URL, to location: URL?) -> URL? {
        guard let location else {
            return nil
        }
        do {
            try FileManager.default.moveItem(at: bundle, to: location)
            return location
        } catch {
            return nil
        }
    }

    static func settle(_ installed: URL) -> URL {
        move(installed, to: settledLocation(of: installed, isTaken: exists)) ?? installed
    }

    @MainActor
    static func relaunchFromLegacyBundleIfNeeded() -> Bool {
        let bundle = UpdateInstaller.runningAppURL
        let parent = bundle.deletingLastPathComponent().path(percentEncoded: false)
        guard !AppEnvironment.isRunningTests,
            let settled = move(
                bundle,
                to: locationAtLaunch(
                    of: bundle,
                    parentIsWritable: FileManager.default.isWritableFile(atPath: parent),
                    isTaken: exists
                )
            )
        else {
            return false
        }
        UpdateInstaller.relaunch(appAt: settled)
        return true
    }
}
