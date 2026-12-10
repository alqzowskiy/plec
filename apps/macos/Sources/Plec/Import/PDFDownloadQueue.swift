import Foundation
import Observation
import PlecCore

nonisolated struct PDFDownloadProgress: Equatable, Sendable {
    let received: UInt64
    let total: UInt64?

    static let starting = PDFDownloadProgress(received: 0, total: nil)

    var fraction: Double? {
        guard let total, total > 0 else {
            return nil
        }
        return min(Double(received) / Double(total), 1)
    }
}

enum PDFDownloadState: Equatable {
    case waiting
    case downloading(PDFDownloadProgress)
    case failed(String)

    var isActive: Bool {
        switch self {
        case .waiting, .downloading: true
        case .failed: false
        }
    }
}

nonisolated final class PDFProgressRelay: PdfDownloadObserver, @unchecked Sendable {
    private let report: @Sendable (PDFDownloadProgress) -> Void

    init(_ report: @escaping @Sendable (PDFDownloadProgress) -> Void) {
        self.report = report
    }

    func progressChanged(received: UInt64, total: UInt64?) {
        report(PDFDownloadProgress(received: received, total: total))
    }
}

@Observable
final class PDFDownloadQueue {
    typealias Downloader = @Sendable (Workspace, String, @escaping @Sendable (PDFDownloadProgress) -> Void) throws -> Void
    typealias Check = @Sendable (Workspace, String) -> Bool

    static let coreDownloader: Downloader = { workspace, id, report in
        _ = try workspace.downloadPdf(id: id, observer: PDFProgressRelay(report))
    }

    static let coreCheck: Check = { workspace, id in
        (try? workspace.needsPdfDownload(id: id)) == true
    }

    static let defaultConcurrency = 2

    private(set) var states: [String: PDFDownloadState] = [:]
    private(set) var completed: [String: Int] = [:]

    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private var running: Set<String> = []
    @ObservationIgnored private var client: VaultClient?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let concurrency: Int
    @ObservationIgnored private let downloader: Downloader
    @ObservationIgnored private let needsDownload: Check

    init(
        concurrency: Int = defaultConcurrency,
        downloader: @escaping Downloader = coreDownloader,
        needsDownload: @escaping Check = coreCheck
    ) {
        self.concurrency = max(concurrency, 1)
        self.downloader = downloader
        self.needsDownload = needsDownload
    }

    func use(_ client: VaultClient?) {
        generation += 1
        self.client = client
        states = [:]
        completed = [:]
        waiting = []
        running = []
    }

    func state(for id: String) -> PDFDownloadState? {
        states[id]
    }

    func completions(for id: String) -> Int {
        completed[id] ?? 0
    }

    func enqueue(_ ids: [String]) async {
        guard let client else {
            return
        }
        var seen: Set<String> = []
        let candidates = ids.filter { id in
            seen.insert(id).inserted && states[id]?.isActive != true
        }
        guard !candidates.isEmpty else {
            return
        }
        let generation = generation
        let check = needsDownload
        let wanted = await Self.runOffTheMainThread {
            candidates.filter { check(client.workspace, $0) }
        }
        guard generation == self.generation else {
            return
        }
        for id in wanted where states[id]?.isActive != true {
            states[id] = .waiting
            waiting.append(id)
        }
        startWaitingDownloads()
    }

    private func startWaitingDownloads() {
        while running.count < concurrency, !waiting.isEmpty {
            start(waiting.removeFirst())
        }
    }

    private func start(_ id: String) {
        guard let client else {
            return
        }
        running.insert(id)
        states[id] = .downloading(.starting)
        let generation = generation
        let downloader = downloader
        let report: @Sendable (PDFDownloadProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                self?.update(id, to: progress, generation: generation)
            }
        }
        Task {
            let outcome = await Self.runOffTheMainThread {
                Result { try downloader(client.workspace, id, report) }
            }
            finish(id, with: outcome, generation: generation)
        }
    }

    private func update(_ id: String, to progress: PDFDownloadProgress, generation: Int) {
        guard generation == self.generation, case .downloading = states[id] else {
            return
        }
        states[id] = .downloading(progress)
    }

    private func finish(_ id: String, with outcome: Result<Void, any Error>, generation: Int) {
        guard generation == self.generation else {
            return
        }
        running.remove(id)
        switch outcome {
        case .success:
            states[id] = nil
            completed[id, default: 0] += 1
        case .failure(let error):
            states[id] = .failed(describe(error))
        }
        startWaitingDownloads()
    }

    private static func runOffTheMainThread<Value: Sendable>(
        _ work: @escaping @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: work())
            }
        }
    }
}
