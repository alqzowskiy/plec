import PluraCore

nonisolated struct VaultClient: Sendable {
    let workspace: Workspace

    func perform<Value: Sendable>(
        _ work: @Sendable @escaping (Workspace) throws -> Value
    ) async throws -> Value {
        let workspace = workspace
        return try await Task.detached(priority: .userInitiated) {
            try work(workspace)
        }.value
    }
}
