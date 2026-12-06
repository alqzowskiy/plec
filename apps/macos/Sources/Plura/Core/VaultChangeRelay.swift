import PluraCore

nonisolated final class VaultChangeRelay: VaultObserver {
    private let continuation: AsyncStream<[VaultChange]>.Continuation

    init(continuation: AsyncStream<[VaultChange]>.Continuation) {
        self.continuation = continuation
    }

    func vaultChanged(changes: [VaultChange]) {
        continuation.yield(changes)
    }

    static func subscribe(to workspace: Workspace) -> AsyncStream<[VaultChange]> {
        let (changes, continuation) = AsyncStream.makeStream(of: [VaultChange].self)
        workspace.subscribe(observer: VaultChangeRelay(continuation: continuation))
        return changes
    }
}
