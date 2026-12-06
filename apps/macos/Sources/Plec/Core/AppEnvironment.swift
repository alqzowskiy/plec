import Foundation

nonisolated enum AppEnvironment {
    static let vaultOverrideVariable = "PLEC_VAULT"

    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static var vaultOverride: String? {
        ProcessInfo.processInfo.environment[vaultOverrideVariable].flatMap { $0.isEmpty ? nil : $0 }
    }

    static let repositoryURL = URL(string: "https://github.com/alqzowskiy/plec")!

    static var bundledServerPath: String {
        Bundle.main.bundleURL
            .appending(path: "Contents", directoryHint: .isDirectory)
            .appending(path: "Helpers", directoryHint: .isDirectory)
            .appending(path: "plec-mcp", directoryHint: .notDirectory)
            .path(percentEncoded: false)
    }
}
