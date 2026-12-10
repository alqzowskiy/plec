import Foundation
import PlecCore
import Testing

@testable import Plec

nonisolated final class FakePDFSource: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [String] = []
    private var running = 0
    private var mostAtOnce = 0
    private var failuresLeft: [String: Int] = [:]
    private var gates: [String: DispatchSemaphore] = [:]
    private let progress: PDFDownloadProgress?

    init(failing: [String: Int] = [:], holding: [String] = [], progress: PDFDownloadProgress? = nil) {
        failuresLeft = failing
        for id in holding {
            gates[id] = DispatchSemaphore(value: 0)
        }
        self.progress = progress
    }

    var startedIDs: [String] {
        lock.withLock { started }
    }

    var largestConcurrency: Int {
        lock.withLock { mostAtOnce }
    }

    func release(_ id: String) {
        lock.withLock { gates[id] }?.signal()
    }

    var downloader: PDFDownloadQueue.Downloader {
        { [self] _, id, report in
            let gate = lock.withLock {
                started.append(id)
                running += 1
                mostAtOnce = max(mostAtOnce, running)
                return gates[id]
            }
            defer {
                lock.withLock { running -= 1 }
            }
            if let progress {
                report(progress)
            }
            if let gate {
                gate.wait()
            } else {
                Thread.sleep(forTimeInterval: 0.03)
            }
            let fails = lock.withLock {
                let left = failuresLeft[id] ?? 0
                failuresLeft[id] = max(left - 1, 0)
                return left > 0
            }
            if fails {
                throw PlecFailure.Network(message: "arXiv is unreachable")
            }
        }
    }
}

struct PDFQueueSpace {
    let folder: URL
    let client: VaultClient

    static func make() async throws -> PDFQueueSpace {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "plec-pdf-queue-\(UUID().uuidString)", directoryHint: .isDirectory)
        let path = folder.path(percentEncoded: false)
        let workspace = try await Task.detached {
            try Workspace.open(path: path, language: .english, seedsStarterData: false)
        }.value
        return PDFQueueSpace(folder: folder, client: VaultClient(workspace: workspace))
    }

    func paper(_ title: String, arxiv: String?) async throws -> String {
        var fields: [Field] = []
        if let arxiv {
            fields.append(Field(name: "arxiv_id", value: .text(value: arxiv)))
        }
        let draft = ObjectDraft(objectType: .paper, title: title, fields: fields, tags: [], body: "")
        return try await client.perform { try $0.createObject(draft: draft) }.id
    }

    func remove() {
        client.workspace.stopWatching()
        client.workspace.unsubscribeAll()
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    let deadline = Date.now.addingTimeInterval(10)
    while !condition(), Date.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@Suite
struct PDFDownloadQueueTests {
    private let everythingNeedsAPDF: PDFDownloadQueue.Check = { _, _ in true }

    @Test
    func manyPapersAreDownloadedTwoAtATimeInTheOrderTheyCameIn() async throws {
        let space = try await PDFQueueSpace.make()
        defer {
            space.remove()
        }
        let ids = (1...7).map { "paper-\($0)" }
        let source = FakePDFSource(holding: ids)
        let queue = PDFDownloadQueue(downloader: source.downloader, needsDownload: everythingNeedsAPDF)
        queue.use(space.client)
        let isDownloading: (String) -> Bool = { id in
            if case .downloading = queue.state(for: id) {
                return true
            }
            return false
        }

        await queue.enqueue(ids)
        #expect(ids.allSatisfy { queue.state(for: $0) != nil })
        for (index, id) in ids.enumerated() {
            let current = Array(ids[index..<min(index + 2, ids.count)])
            await waitUntil { Set(source.startedIDs).isSuperset(of: current) }
            #expect(ids.filter(isDownloading) == current)
            #expect(ids[min(index + 2, ids.count)...].allSatisfy { queue.state(for: $0) == .waiting })
            source.release(id)
            await waitUntil { queue.state(for: id) == nil }
        }

        #expect(source.startedIDs.count == ids.count)
        #expect(source.largestConcurrency == 2)
        #expect(queue.completions(for: "paper-3") == 1)
    }

    @Test
    func onlyArxivPapersWithoutTheirFileAreQueued() async throws {
        let space = try await PDFQueueSpace.make()
        defer {
            space.remove()
        }
        let wanted = try await space.paper("Attention Is All You Need", arxiv: "1706.03762")
        let plain = try await space.paper("A book chapter", arxiv: nil)
        let alreadyThere = try await space.paper("Deep Residual Learning", arxiv: "1512.03385")
        _ = try await space.client.perform {
            try $0.attachPdf(id: alreadyThere, suggestedName: "resnet.pdf", bytes: Data("%PDF-1.7 kept".utf8))
        }
        let source = FakePDFSource()
        let queue = PDFDownloadQueue(downloader: source.downloader)
        queue.use(space.client)

        await queue.enqueue([wanted, plain, alreadyThere])
        await waitUntil { queue.state(for: wanted) == nil }

        #expect(source.startedIDs == [wanted])
        #expect(queue.state(for: plain) == nil)
        #expect(queue.state(for: alreadyThere) == nil)
    }

    @Test
    func aBibtexLibraryQueuesOnlyItsArxivPapersAndStillTwoAtATime() async throws {
        let space = try await PDFQueueSpace.make()
        defer {
            space.remove()
        }
        let arxivEntries = (1...6).map { number in
            "@article{paper\(number), title = {Paper \(number)}, eprint = {2301.1234\(number)}, archivePrefix = {arXiv}}"
        }
        let library = (arxivEntries + ["@book{chapter, title = {A book without arXiv}}"]).joined(separator: "\n")
        let result = try await space.client.perform { try $0.importBibtex(text: library) }
        let outcome = BibtexOutcome(result)
        #expect(outcome.paperIDs.count == 7)
        let source = FakePDFSource()
        let queue = PDFDownloadQueue(downloader: source.downloader)
        queue.use(space.client)

        await queue.enqueue(outcome.paperIDs)
        await waitUntil { outcome.paperIDs.allSatisfy { queue.state(for: $0) == nil } }

        #expect(source.startedIDs.count == 6)
        #expect(source.largestConcurrency == 2)
        let again = BibtexOutcome(try await space.client.perform { try $0.importBibtex(text: library) })
        #expect(Set(again.paperIDs) == Set(outcome.paperIDs))
    }

    @Test
    func progressIsShownWhileThePDFArrives() async throws {
        let space = try await PDFQueueSpace.make()
        defer {
            space.remove()
        }
        let halfway = PDFDownloadProgress(received: 1_200_000, total: 4_800_000)
        let source = FakePDFSource(holding: ["paper"], progress: halfway)
        let queue = PDFDownloadQueue(downloader: source.downloader, needsDownload: everythingNeedsAPDF)
        queue.use(space.client)

        await queue.enqueue(["paper"])
        await waitUntil { queue.state(for: "paper") == .downloading(halfway) }

        #expect(queue.state(for: "paper") == .downloading(halfway))
        #expect(halfway.fraction == 0.25)
        source.release("paper")
        await waitUntil { queue.state(for: "paper") == nil }
        #expect(queue.state(for: "paper") == nil)
    }

    @Test
    func aPaperWaitingBehindOthersSaysSo() async throws {
        let space = try await PDFQueueSpace.make()
        defer {
            space.remove()
        }
        let source = FakePDFSource(holding: ["first", "second"])
        let queue = PDFDownloadQueue(downloader: source.downloader, needsDownload: everythingNeedsAPDF)
        queue.use(space.client)

        await queue.enqueue(["first", "second", "third"])

        #expect(queue.state(for: "third") == .waiting)
        await waitUntil { source.startedIDs.count == 2 }
        #expect(Set(source.startedIDs) == ["first", "second"])
        #expect(queue.state(for: "third") == .waiting)
        source.release("first")
        source.release("second")
        await waitUntil { queue.state(for: "third") == nil }
        #expect(source.startedIDs.last == "third")
    }

    @Test
    func aFailedDownloadIsReportedAndCanBeTriedAgain() async throws {
        let space = try await PDFQueueSpace.make()
        defer {
            space.remove()
        }
        let source = FakePDFSource(failing: ["paper": 1])
        let queue = PDFDownloadQueue(downloader: source.downloader, needsDownload: everythingNeedsAPDF)
        queue.use(space.client)

        await queue.enqueue(["paper"])
        await waitUntil { queue.state(for: "paper") == .failed("arXiv is unreachable") }
        #expect(queue.state(for: "paper") == .failed("arXiv is unreachable"))
        #expect(queue.completions(for: "paper") == 0)

        await queue.enqueue(["paper"])
        await waitUntil { queue.state(for: "paper") == nil }

        #expect(source.startedIDs == ["paper", "paper"])
        #expect(queue.completions(for: "paper") == 1)
    }

    @Test
    func aPaperAlreadyInTheQueueIsNotDownloadedTwice() async throws {
        let space = try await PDFQueueSpace.make()
        defer {
            space.remove()
        }
        let source = FakePDFSource(holding: ["paper"])
        let queue = PDFDownloadQueue(downloader: source.downloader, needsDownload: everythingNeedsAPDF)
        queue.use(space.client)

        await queue.enqueue(["paper"])
        await queue.enqueue(["paper", "paper"])
        source.release("paper")
        await waitUntil { queue.state(for: "paper") == nil }

        #expect(source.startedIDs == ["paper"])
    }

    @Test
    func switchingSpacesForgetsTheDownloadsOfTheOldOne() async throws {
        let space = try await PDFQueueSpace.make()
        defer {
            space.remove()
        }
        let source = FakePDFSource(holding: ["paper", "other"])
        let queue = PDFDownloadQueue(downloader: source.downloader, needsDownload: everythingNeedsAPDF)
        queue.use(space.client)
        await queue.enqueue(["paper", "other", "later"])

        queue.use(nil)
        #expect(queue.state(for: "paper") == nil)
        #expect(queue.state(for: "later") == nil)
        source.release("paper")
        source.release("other")
        try await Task.sleep(for: .milliseconds(200))

        #expect(queue.state(for: "paper") == nil)
        #expect(queue.completions(for: "paper") == 0)
        #expect(Set(source.startedIDs) == ["paper", "other"])
        await queue.enqueue(["third"])
        #expect(queue.state(for: "third") == nil)
    }
}
