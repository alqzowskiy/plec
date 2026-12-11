import Foundation
import PlecCore
import Testing

@testable import Plec

private func staleness(
    state: Freshness,
    reason: StaleReason? = nil,
    verified: String? = "0123456789abcdef0123456789abcdef01234567",
    sources: [SourceState] = []
) -> NoteStaleness {
    NoteStaleness(
        id: "note",
        objectType: ObjectType(id: "module"),
        title: "Sync",
        path: "Modules/Sync.md",
        state: state,
        reason: reason,
        verified: verified,
        sources: sources,
        changed: Array(Set(sources.flatMap(\.changed))).sorted()
    )
}

private func status(
    rootState: ProjectRootState = .ready,
    isGit: Bool = true,
    gitAvailable: Bool = true,
    head: String? = "fedcba9876543210fedcba9876543210fedcba98",
    branch: String? = "main",
    notes: UInt64 = 3,
    stale: UInt64 = 1
) -> ProjectStatus {
    ProjectStatus(
        root: "../code",
        path: "/Users/someone/code",
        rootState: rootState,
        isGit: isGit,
        gitAvailable: gitAvailable,
        head: head,
        branch: branch,
        notes: notes,
        fresh: notes - stale,
        stale: stale,
        unknown: 0
    )
}

@Suite
struct StaleBadgeTests {
    @Test
    func onlyStaleNotesShowTheBadge() {
        #expect(ProjectMemoryDisplay.showsBadge(staleness(state: .stale, reason: .sourcesChanged)))
        #expect(ProjectMemoryDisplay.showsBadge(staleness(state: .stale, reason: .neverVerified)))
        #expect(!ProjectMemoryDisplay.showsBadge(staleness(state: .fresh)))
        #expect(!ProjectMemoryDisplay.showsBadge(staleness(state: .unknown, reason: .gitUnavailable)))
    }

    @Test
    func theBadgeSaysWhyTheNoteIsStale() {
        let changed = staleness(
            state: .stale,
            reason: .sourcesChanged,
            sources: [
                SourceState(path: "src", changed: ["src/a.rs", "src/b.rs"], missing: false),
            ]
        )
        #expect(ProjectMemoryDisplay.badgeHelp(changed) == "2 files changed since the last check.")
        let one = staleness(
            state: .stale,
            reason: .sourcesChanged,
            sources: [SourceState(path: "src/a.rs", changed: ["src/a.rs"], missing: false)]
        )
        #expect(ProjectMemoryDisplay.badgeHelp(one) == "1 file changed since the last check.")
        #expect(
            ProjectMemoryDisplay.badgeHelp(staleness(state: .stale, reason: .neverVerified))
                == "This note was never checked against its sources."
        )
        #expect(
            ProjectMemoryDisplay.badgeHelp(staleness(state: .stale, reason: .unknownCommit))
                .contains("no longer in the repository")
        )
        #expect(ProjectMemoryDisplay.shortCommit("0123456789abcdef") == "0123456")
        #expect(ProjectMemoryDisplay.shortCommit("  ") == nil)
        #expect(ProjectMemoryDisplay.shortCommit(nil) == nil)
    }

    @Test
    func theModelKnowsWhichNotesAreStale() {
        let model = ProjectMemoryModel()
        #expect(!model.isProjectSpace)
        let stale = staleness(state: .stale, reason: .sourcesChanged)
        var fresh = staleness(state: .fresh)
        fresh = NoteStaleness(
            id: "other",
            objectType: fresh.objectType,
            title: "Index",
            path: "Modules/Index.md",
            state: .fresh,
            reason: nil,
            verified: fresh.verified,
            sources: [],
            changed: []
        )
        model.apply(ProjectReport(status: status(), notes: [stale, fresh]))
        #expect(model.isProjectSpace)
        #expect(model.isStale("note"))
        #expect(!model.isStale("other"))
        #expect(!model.isStale("missing"))
        #expect(model.staleness(of: "other")?.title == "Index")
        model.apply(nil)
        #expect(!model.isProjectSpace)
        #expect(model.staleness(of: "note") == nil)
    }
}

@Suite
struct SourcesSectionModelTests {
    @Test
    func changedAndMissingSourcesAreMarked() {
        let note = staleness(
            state: .stale,
            reason: .sourcesChanged,
            sources: [
                SourceState(path: "src/sync.rs", changed: ["src/sync.rs"], missing: false),
                SourceState(path: "docs/", changed: ["docs/guide.md"], missing: false),
                SourceState(path: "src/**/*.rs", changed: [], missing: false),
                SourceState(path: "gone.rs", changed: [], missing: true),
            ]
        )
        let section = SourcesSectionModel(staleness: note, status: status())
        #expect(section.rows.map(\.path) == ["src/sync.rs", "docs/", "src/**/*.rs", "gone.rs"])
        #expect(section.rows.map(\.state) == [.changed, .changed, .unchanged, .missing])
        #expect(section.rows[0].changedFiles.isEmpty)
        #expect(section.rows[1].changedFiles == ["docs/guide.md"])
        #expect(section.rows[0].symbolName == "doc.text")
        #expect(section.rows[1].symbolName == "folder")
        #expect(section.rows[2].isPattern)
        #expect(section.rows[2].symbolName == "asterisk")
        #expect(section.caption == "Checked at 0123456")
        #expect(section.canMarkChecked)
    }

    @Test
    func aNoteThatWasNeverCheckedSaysSo() {
        let note = staleness(
            state: .stale,
            reason: .neverVerified,
            verified: nil,
            sources: [SourceState(path: "src", changed: [], missing: false)]
        )
        let section = SourcesSectionModel(staleness: note, status: status())
        #expect(section.caption == "Never checked")
        #expect(section.rows[0].state == .unchanged)
    }

    @Test
    func sourcesOfAnUnknownNoteAreNeitherChangedNorUnchanged() {
        let note = staleness(
            state: .unknown,
            reason: .rootUnreachable,
            sources: [SourceState(path: "src", changed: [], missing: false)]
        )
        let section = SourcesSectionModel(staleness: note, status: status(rootState: .missing))
        #expect(section.rows[0].state == .unknown)
        #expect(section.caption == nil)
    }

    @Test
    func markingAsCheckedNeedsAGitRepositoryWithACommit() {
        let note = staleness(state: .fresh)
        let plain = SourcesSectionModel(staleness: note, status: status(isGit: false, head: nil, branch: nil))
        #expect(!plain.canMarkChecked)
        #expect(plain.markHelp.contains("not a git repository"))
        #expect(plain.caption == "Compared by modification time")
        let noGit = SourcesSectionModel(
            staleness: note,
            status: status(isGit: false, gitAvailable: false, head: nil, branch: nil)
        )
        #expect(!noGit.canMarkChecked)
        #expect(noGit.markHelp.contains("Git is not installed"))
        #expect(!SourcesSectionModel(staleness: note, status: status(head: nil)).canMarkChecked)
        #expect(!SourcesSectionModel(staleness: note, status: status(rootState: .notSet)).canMarkChecked)
        #expect(!SourcesSectionModel(staleness: note, status: status(rootState: .missing)).canMarkChecked)
        #expect(!SourcesSectionModel(staleness: note, status: nil).canMarkChecked)
        let ready = SourcesSectionModel(staleness: note, status: status())
        #expect(ready.canMarkChecked)
        #expect(ready.markHelp.contains("current commit"))
    }
}

@Suite
struct ProjectRootDisplayTests {
    @Test
    func theBannerShowsOnlyWhenTheFolderIsUnsetOrGone() {
        #expect(ProjectRootDisplay.banner(for: nil) == nil)
        #expect(ProjectRootDisplay.banner(for: status()) == nil)
        #expect(ProjectRootDisplay.banner(for: status(rootState: .notSet))?.title == "Choose the code folder")
        let missing = ProjectRootDisplay.banner(for: status(rootState: .missing))
        #expect(missing?.title == "The code folder is missing")
        #expect(missing?.detail.contains("/Users/someone/code") == true)
        #expect(ProjectRootDisplay.banner(for: status(rootState: .notAFolder))?.detail.contains("not a folder") == true)
    }

    @Test
    func theStatusLineDescribesTheFolder() {
        #expect(ProjectRootDisplay.stateText(status()) == "Git repository, branch main at fedcba9")
        #expect(ProjectRootDisplay.stateText(status(branch: nil)) == "Git repository at fedcba9")
        #expect(ProjectRootDisplay.stateText(status(head: nil)) == "Git repository without commits")
        #expect(ProjectRootDisplay.stateText(status(isGit: false)).hasPrefix("Not a git repository"))
        #expect(ProjectRootDisplay.stateText(status(rootState: .notSet)) == "No code folder chosen")
        #expect(ProjectRootDisplay.staleText(status()) == "Stale notes: 1 of 3")
    }

    @Test
    func russianTextsAreTranslatedWithTheirNumbers() throws {
        let path = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let russian = try #require(Bundle(path: path))
        let locale = Locale(identifier: "ru")
        func ru(_ key: String, _ arguments: any CVarArg...) -> String {
            String(format: russian.localizedString(forKey: key, value: nil, table: nil), locale: locale, arguments: arguments)
        }
        #expect(ru("Stale") == "Устарело")
        #expect(ru("Mark as Checked") == "Отметить как проверенную")
        #expect(ru("Sources") == "Источники")
        #expect(ru("Choose Folder…") == "Выбрать папку…")
        #expect(ru("%lld files changed since the last check.", 1) == "С последней проверки изменился 1 файл.")
        #expect(ru("%lld files changed since the last check.", 3) == "С последней проверки изменились 3 файла.")
        #expect(ru("%lld files changed since the last check.", 5) == "С последней проверки изменились 5 файлов.")
        #expect(ru("Git repository, branch %@ at %@", "main", "abc1234") == "Репозиторий git, ветка main, коммит abc1234")
        #expect(ru("Stale notes: %lld of %lld", 2, 9) == "Устаревших заметок: 2 из 9")
        #expect(ru("Checked at %@", "abc1234") == "Проверено на коммите abc1234")
    }
}

@MainActor
@Suite(.serialized)
struct ProjectMemoryModelTests {
    private func makeProject(codeFolder: (URL) throws -> URL?) async throws -> (URL, VaultClient) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "plec-project-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let code = try codeFolder(root)
        let path = root.appending(path: "Memory", directoryHint: .isDirectory).path(percentEncoded: false)
        let codePath = code?.path(percentEncoded: false)
        let workspace = try await Task.detached {
            try Workspace.create(
                path: path,
                preset: .project,
                language: .english,
                seedsStarterData: false,
                projectRoot: codePath
            )
        }.value
        return (root, VaultClient(workspace: workspace))
    }

    private func setModified(_ url: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    @Test
    func aPlainCodeFolderReportsNotesThatAreOlderThanTheirSources() async throws {
        let (root, client) = try await makeProject { root in
            let code = root.appending(path: "code", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
            try Data("fn main() {}\n".utf8).write(to: code.appending(path: "main.rs"))
            try setModified(code.appending(path: "main.rs"), Date().addingTimeInterval(-3600))
            return code
        }
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let draft = ObjectDraft(
            objectType: ObjectType(id: "module"),
            title: "Main",
            fields: [Field(name: "sources", value: .list(values: ["main.rs", "gone.rs"]))],
            tags: [],
            body: ""
        )
        let note = try await client.perform { try $0.createObject(draft: draft) }
        let model = ProjectMemoryModel()
        var failures: [String] = []
        model.onFailure = { failures.append($0) }
        model.use(client)
        await model.load()
        let status = try #require(model.status)
        #expect(status.rootState == .ready)
        #expect(!status.isGit)
        #expect(ProjectRootDisplay.banner(for: status) == nil)
        #expect(!model.isStale(note.id))
        let section = SourcesSectionModel(staleness: try #require(model.staleness(of: note.id)), status: status)
        #expect(section.rows.map(\.state) == [.unchanged, .missing])
        #expect(!section.canMarkChecked)

        try setModified(root.appending(path: "code/main.rs"), Date().addingTimeInterval(3600))
        await model.load()
        #expect(model.isStale(note.id))
        #expect(model.staleness(of: note.id)?.changed == ["main.rs"])

        #expect(await model.markVerified(note.id) == false)
        #expect(failures.count == 1)

        await model.setRoot(root.appending(path: "elsewhere").path(percentEncoded: false))
        #expect(model.status?.rootState == .missing)
        #expect(model.status?.root?.hasSuffix("elsewhere") == true)
        #expect(ProjectRootDisplay.banner(for: model.status) != nil)
        #expect(model.staleness(of: note.id)?.state == .unknown)
    }

    @Test
    func aSpaceWithoutProjectMemoryHasNoStatus() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "plec-research-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let path = root.path(percentEncoded: false)
        let workspace = try await Task.detached {
            try Workspace.open(path: path, language: .english, seedsStarterData: false)
        }.value
        let model = ProjectMemoryModel()
        model.use(VaultClient(workspace: workspace))
        await model.load()
        #expect(model.status == nil)
        #expect(!model.isProjectSpace)
        #expect(ProjectRootDisplay.banner(for: model.status) == nil)
        model.use(nil)
        await model.load()
        #expect(model.notes.isEmpty)
    }
}
