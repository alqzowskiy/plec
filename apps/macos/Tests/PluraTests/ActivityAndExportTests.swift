import AppKit
import Foundation
import PDFKit
import PluraCore
import SwiftUI
import Testing

@testable import Plura

@MainActor
@Suite(.serialized)
struct ActivityAndExportTests {
    private func entry(_ id: String, session: String, actor: String, undone: Bool = false) -> ActivityEntry {
        ActivityEntry(
            id: id,
            time: "2026-12-06T10:00:00Z",
            actor: actor,
            session: session,
            action: .created,
            subject: "Subject \(id)",
            objectType: .idea,
            objectId: id,
            path: "Ideas/\(id).md",
            fileCount: 1,
            undone: undone
        )
    }

    @Test
    func entriesAreGroupedBySessionInTheirOrder() {
        let sessions = ActivitySession.grouped([
            entry("c", session: "two", actor: "Codex"),
            entry("b", session: "one", actor: "Claude Desktop", undone: true),
            entry("a", session: "one", actor: "Claude Desktop"),
        ])
        #expect(sessions.map(\.id) == ["two", "one"])
        #expect(sessions[1].actor == "Claude Desktop")
        #expect(sessions[1].entries.map(\.id) == ["b", "a"])
        #expect(sessions[1].pendingCount == 1)
        #expect(sessions[0].startedAt != nil)
        #expect(ActivitySession.grouped([]).isEmpty)
        #expect(ActivityClock.date(from: "not a date") == nil)
    }

    @Test
    func importInputIsRecognized() {
        #expect(ImportInput.classify("  ") == nil)
        #expect(ImportInput.classify(" 10.1145/3635636.3656204 ") == .reference("10.1145/3635636.3656204"))
        #expect(ImportInput.classify("@article{a, title={T}}") == .bibtex("@article{a, title={T}}"))
        #expect(ImportInput.looksImportable("https://arxiv.org/abs/1706.03762"))
        #expect(ImportInput.looksImportable("https://doi.org/10.1145/3635636.3656204"))
        #expect(ImportInput.looksImportable("10.1145/3635636.3656204"))
        #expect(!ImportInput.looksImportable("a sentence copied from somewhere"))
        #expect(!ImportInput.looksImportable("arxiv\nsecond line"))
    }

    @Test
    func agentChangesAreListedAndUndoneFromTheApp() async throws {
        let vault = try await SampleVault.make()
        let client = try #require(vault.model.client)
        let before = try await client.perform { try $0.counts().ideas }
        let agent = try Workspace.open(
            path: vault.root.path(percentEncoded: false),
            language: .english,
            seedsStarterData: false
        )
        agent.setActor(name: "Test Agent", session: "session-under-test")
        _ = try agent.createObject(
            draft: ObjectDraft(objectType: .idea, title: "Agent idea", fields: [], tags: [], body: "")
        )
        _ = try agent.createObject(
            draft: ObjectDraft(objectType: .idea, title: "Second agent idea", fields: [], tags: [], body: "")
        )

        let entries = try await client.perform { try $0.listActivity(limit: 50) }
        let sessions = ActivitySession.grouped(entries)
        #expect(sessions.count == 1)
        #expect(sessions.first?.actor == "Test Agent")
        #expect(sessions.first?.entries.count == 2)

        vault.model.selection = .activity
        let window = SnapshotWindow(
            size: CGSize(width: 1100, height: 700),
            appearance: .aqua,
            content: RootView()
                .environment(vault.model)
                .environment(UpdateModel(defaults: UserDefaults(suiteName: "plura.tests.activity") ?? .standard))
        )
        await window.settle()
        window.write(named: "activity-light")
        window.close()

        let summary = try await client.perform { try $0.undoActivitySession(session: "session-under-test") }
        #expect(summary.undone == 2)
        #expect(summary.skipped == 0)
        let after = try await client.perform { try $0.counts().ideas }
        #expect(after == before)
        let undone = try await client.perform { try $0.listActivity(limit: 50) }
        #expect(undone.filter { !$0.undone }.isEmpty)
    }

    @Test
    func theSpaceIsExportedAsHTMLPDFAndBibTeX() async throws {
        let vault = try await SampleVault.make()
        let client = try #require(vault.model.client)
        let folder = FileManager.default.temporaryDirectory.appending(path: "plura-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
        }

        let page = folder.appending(path: "space.html")
        try await SpaceExporter.write(.html, client: client, spaceName: "Sample space", to: page)
        let html = try String(contentsOf: page, encoding: .utf8)
        #expect(html.hasPrefix("<!doctype html>"))
        #expect(html.contains("<title>Sample space</title>"))
        #expect(html.contains("Pipeline"))

        let library = folder.appending(path: "space.bib")
        try await SpaceExporter.write(.bibtex, client: client, spaceName: "Sample space", to: library)
        let bibtex = try String(contentsOf: library, encoding: .utf8)
        #expect(bibtex.hasPrefix("@"))
        #expect(bibtex.contains("title = {"))

        let report = folder.appending(path: "space.pdf")
        try await SpaceExporter.write(.pdf, client: client, spaceName: "Sample space", to: report)
        let document = try #require(PDFDocument(url: report))
        #expect(document.pageCount >= 1)
        #expect(document.string?.contains("Sample space") == true)
    }

    @Test
    func copyingACitationPutsTextOnThePasteboard() async throws {
        let vault = try await SampleVault.make()
        let client = try #require(vault.model.client)
        let query = ListQuery(
            objectType: .paper,
            direction: nil,
            tag: nil,
            status: nil,
            stance: nil,
            sort: .title,
            descending: false,
            limit: 1,
            offset: 0
        )
        let paper = try #require(try await client.perform { try $0.listObjects(query: query).items.first })
        let citation = try await client.perform { try $0.citation(id: paper.id) }
        #expect(citation.contains(paper.title.trimmingCharacters(in: CharacterSet(charactersIn: "."))))
        let single = try await client.perform { try $0.exportBibtex(ids: [paper.id]) }
        #expect(single.components(separatedBy: "\n@").count == 1)
    }
}
