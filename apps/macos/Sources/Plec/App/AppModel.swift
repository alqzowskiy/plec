import Foundation
import Observation
import PlecCore

enum SidebarSelection: Hashable {
    case home
    case objects(ObjectType)
    case board(String)
    case tag(String)
    case activity
    case trash
}

@Observable
final class AppModel {
    enum Phase: Equatable {
        case loading
        case needsSpace
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var client: VaultClient?
    private(set) var vaultPath = ""
    private(set) var counts = VaultCounts(
        papers: 0, concepts: 0, ideas: 0, directions: 0, boards: 0, trashed: 0
    )
    private(set) var boards: [BoardSummary] = []
    private(set) var tags: [TagCount] = []
    private(set) var spaceTypes: [TypeDefinition] = []
    private(set) var typeCatalog = TypeCatalog.research
    private(set) var typeCounts: [ObjectType: UInt64] = [:]
    private(set) var spaceStatus: SpaceStatus?
    private(set) var spaces: [Space] = []
    private(set) var objectsVersion = 0
    private(set) var boardsVersion = 0
    private(set) var trashVersion = 0
    private(set) var changedObjectIDs: Set<String> = []
    private(set) var titleFocusToken = 0
    private(set) var listSearchFocusToken = 0

    var selection: SidebarSelection? = .home {
        didSet {
            reportViewing()
            locationMayHaveChanged()
            agentActivity.isActivityOpen = selection == .activity
        }
    }
    var selectedObjectID: String? {
        didSet {
            reportViewing()
            locationMayHaveChanged()
        }
    }

    var viewingID: String? {
        switch selection {
        case .board(let path): PresenceTarget.board(path)
        case .objects, .tag: selectedObjectID
        case .home, .activity, .trash, nil: nil
        }
    }

    @ObservationIgnored private var reportedViewing: String?

    private func reportViewing() {
        let current = viewingID
        guard current != reportedViewing else {
            return
        }
        reportedViewing = current
        sync.setViewing(current)
    }

    var settingsTab: SettingsTab = .general
    var invitingTeam: TeamRecord?
    var history = NavigationHistory()
    var recentItems: [RecentItem] = []
    @ObservationIgnored var hasPendingLocation = false
    @ObservationIgnored var isShowingRecordedLocation = false
    var isQuickOpenPresented = false
    var isNewItemChooserPresented = false
    var isArxivImportPresented = false
    var isOnboardingPresented = false
    var isNewSpacePresented = false
    var alertMessage: String?

    var isShareSheetPresented = false
    var joiningSpace: SharedSpaceRecord?
    private(set) var spaceLink: LinkRecord?

    let account: AccountModel
    let teamSpaces: TeamSpacesModel
    let sync: SyncSessionModel
    let pdfDownloads: PDFDownloadQueue
    let teams: TeamsModel
    let navigationMemory: NavigationMemory
    let agentActivity: AgentActivityModel
    let listViews: ListViewMemory
    let projectMemory = ProjectMemoryModel()

    private var changeTask: Task<Void, Never>?

    init(
        account: AccountModel = .live(),
        teamSpaces: TeamSpacesModel? = nil,
        sync: SyncSessionModel? = nil,
        pdfDownloads: PDFDownloadQueue = PDFDownloadQueue(),
        teams: TeamsModel? = nil,
        navigationMemory: NavigationMemory = .live(),
        agentActivity: AgentActivityModel? = nil,
        listViews: ListViewMemory = .live()
    ) {
        let teamSpaces = teamSpaces ?? .live(account: account)
        self.account = account
        self.navigationMemory = navigationMemory
        self.listViews = listViews
        self.agentActivity = agentActivity ?? AgentActivityModel()
        self.teamSpaces = teamSpaces
        self.pdfDownloads = pdfDownloads
        self.sync = sync ?? SyncSessionModel(account: account, teamSpaces: teamSpaces)
        self.teams = teams ?? TeamsModel(account: account)
        account.signInChanged = { [weak self] signedIn in
            Task {
                await self?.accountChanged(signedIn: signedIn)
            }
        }
        self.sync.remoteObjectsChanged = { [weak self] ids in
            self?.changedObjectIDs = Set(ids)
        }
        self.teams.membershipChanged = { [weak self] in
            await self?.refreshTeamSpaces()
        }
        projectMemory.onFailure = { [weak self] message in
            self?.alertMessage = message
        }
    }

    var currentSpaceTeam: TeamRecord? {
        guard let spaceID = spaceLink?.spaceId,
            let teamID = teamSpaces.spaces.first(where: { $0.id == spaceID })?.team.id
        else {
            return nil
        }
        return account.teams.first { $0.id == teamID }
    }

    func showAccountSettings() {
        settingsTab = .account
        Task {
            await teams.refresh()
        }
    }

    func start() async {
        guard !AppEnvironment.isRunningTests, client == nil else {
            return
        }
        Task {
            await account.restore()
        }
        let saved = AppEnvironment.vaultOverride ?? savedVaultPath()
        guard let saved, FileManager.default.fileExists(atPath: saved) else {
            showFirstSpaceScreen()
            return
        }
        await openVault(at: saved)
    }

    private func showFirstSpaceScreen() {
        changeTask?.cancel()
        agentActivity.close()
        sync.close()
        if let previous = client?.workspace {
            previous.stopWatching()
            previous.unsubscribeAll()
        }
        client = nil
        pdfDownloads.use(nil)
        projectMemory.use(nil)
        vaultPath = ""
        spaceLink = nil
        selectedObjectID = nil
        refreshSpaces()
        phase = .needsSpace
    }

    private(set) var foundSpaces: [Space] = []
    @ObservationIgnored var spaceFolderScanner: @Sendable () -> [Space] = { foundSpaceFolders() }

    var currentSpaceName: String {
        spaces.first { $0.path == vaultPath }?.name
            ?? URL(fileURLWithPath: vaultPath).lastPathComponent
    }

    func refreshSpaces() {
        spaces = listSpaces()
    }

    func refreshFoundSpaces() async {
        let scanner = spaceFolderScanner
        foundSpaces = await Task.detached(priority: .utility) {
            scanner()
        }.value
    }

    func switchSpace(to space: Space) async {
        guard space.path != vaultPath else {
            return
        }
        await chooseVault(at: space.path)
    }

    @ObservationIgnored var spaceRegistry = SpaceRegistry.live

    func createSpace(
        named name: String,
        preset: SpacePreset = .research,
        withStarterData: Bool = false,
        projectRoot: String? = nil
    ) async {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return
        }
        let registry = spaceRegistry
        let folder = await Task.detached(priority: .userInitiated) {
            registry.newFolder(cleaned)
        }.value
        do {
            try registry.register(cleaned, folder)
            try registry.saveCurrent(folder)
        } catch {
            alertMessage = describe(error)
            return
        }
        guard preset != .research else {
            await openVault(at: folder, seedsStarterData: withStarterData)
            return
        }
        let root = projectRoot?.trimmingCharacters(in: .whitespacesAndNewlines)
        await openVault(at: folder) {
            try Workspace.create(
                path: folder,
                preset: preset,
                language: systemLanguage(),
                seedsStarterData: false,
                projectRoot: root?.isEmpty == false ? root : nil
            )
        }
    }

    func addExistingSpace(at folder: String) async {
        do {
            try registerSpace(name: "", path: folder)
        } catch {
            alertMessage = describe(error)
        }
        await chooseVault(at: folder)
    }

    func forget(_ space: Space) async {
        do {
            try forgetSpace(path: space.path)
        } catch {
            alertMessage = describe(error)
        }
        guard space.path == vaultPath else {
            refreshSpaces()
            return
        }
        if let next = listSpaces().first(where: { $0.isAvailable }) {
            await chooseVault(at: next.path)
        } else {
            showFirstSpaceScreen()
        }
    }

    func openVault(at path: String, seedsStarterData: Bool = false) async {
        await openVault(at: path) {
            try Workspace.open(
                path: path,
                language: systemLanguage(),
                seedsStarterData: seedsStarterData
            )
        }
    }

    private func openVault(at path: String, opening: @escaping @Sendable () throws -> Workspace) async {
        commitPendingLocation()
        phase = .loading
        changeTask?.cancel()
        agentActivity.close()
        sync.close()
        if let previous = client?.workspace {
            previous.stopWatching()
            previous.unsubscribeAll()
        }
        client = nil
        pdfDownloads.use(nil)
        projectMemory.use(nil)
        do {
            let workspace = try await Task.detached(priority: .userInitiated) {
                try opening()
            }.value
            let changes = VaultChangeRelay.subscribe(to: workspace)
            try? workspace.startWatching()
            let opened = VaultClient(workspace: workspace)
            client = opened
            pdfDownloads.use(opened)
            projectMemory.use(opened)
            vaultPath = workspace.rootPath()
            spaceLink = syncLink(spacePath: vaultPath)
            refreshSpaces()
            await refreshSidebar()
            await agentActivity.open(space: vaultPath, journal: AgentActivityModel.journal(of: opened))
            await restoreLastLocation()
            phase = .ready
            await sync.open(workspace: workspace, path: vaultPath)
            if account.isSignedIn {
                Task {
                    await refreshTeamSpaces()
                }
            }
            changeTask = Task { [weak self] in
                for await batch in changes {
                    self?.apply(batch)
                }
            }
        } catch {
            phase = .failed(describe(error))
        }
    }

    func chooseVault(at path: String) async {
        do {
            try savePlecVaultPath(path)
        } catch {
            alertMessage = describe(error)
        }
        await openVault(at: path)
    }

    var canShareCurrentSpace: Bool {
        account.isSignedIn && client != nil && spaceLink == nil
    }

    func refreshTeamSpaces() async {
        let current = [vaultPath].filter { !$0.isEmpty }
        let linked = await Task.detached(priority: .utility) {
            let paths = listSpaces().map(\.path) + current
            return Set(paths.compactMap { syncLink(spacePath: $0)?.spaceId })
        }.value
        await teamSpaces.refresh(localSpaceIDs: linked)
    }

    enum ShareTarget: Equatable {
        case existing(TeamRecord)
        case newTeam(String)
    }

    struct ShareAttempt: Equatable {
        var team: TeamRecord?
        var shared: Bool
    }

    func shareCurrentSpace(to target: ShareTarget, inviting addresses: String) async -> ShareAttempt {
        let emails = EmailList.addresses(in: addresses)
        if let invalid = EmailList.invalid(in: emails) {
            teamSpaces.reportSharingFailure(TeamStrings.notAnAddress(invalid))
            return ShareAttempt(team: nil, shared: false)
        }
        teamSpaces.reportSharingStarted()
        let team: TeamRecord
        switch target {
        case .existing(let existing):
            team = existing
        case .newTeam(let name):
            guard let created = await teams.createTeam(named: name) else {
                teamSpaces.reportSharingFailure(teams.problem ?? TeamStrings.offline)
                return ShareAttempt(team: nil, shared: false)
            }
            team = created
        }
        if !emails.isEmpty, !(await teams.invite(addresses, to: team)) {
            teamSpaces.reportSharingFailure(teams.problem ?? TeamStrings.offline)
            return ShareAttempt(team: team, shared: false)
        }
        return ShareAttempt(team: team, shared: await shareCurrentSpace(with: team))
    }

    func shareCurrentSpace(with team: TeamRecord) async -> Bool {
        guard let client else {
            return false
        }
        let workspace = client.workspace
        let shared = await teamSpaces.share(workspace: workspace, team: team, name: currentSpaceName)
        guard shared != nil else {
            return false
        }
        guard self.client?.workspace === workspace else {
            return true
        }
        let root = workspace.rootPath()
        spaceLink = syncLink(spacePath: root)
        if spaceLink != nil {
            await sync.open(workspace: workspace, path: root)
        }
        return true
    }

    func defaultFolder(for space: SharedSpaceRecord) async -> String {
        let name = space.name
        return await Task.detached(priority: .userInitiated) {
            newSpaceFolder(name: name)
        }.value
    }

    func openTeamSpace(_ space: SharedSpaceRecord, at folder: String) async -> Bool {
        guard let path = await teamSpaces.join(space, into: folder) else {
            return false
        }
        do {
            try registerSpace(name: space.name, path: path)
        } catch {
            alertMessage = describe(error)
        }
        await chooseVault(at: path)
        return true
    }

    private func accountChanged(signedIn: Bool) async {
        if let client {
            await sync.open(workspace: client.workspace, path: vaultPath)
        }
        if signedIn {
            await refreshTeamSpaces()
            await teams.refresh()
        } else {
            teamSpaces.clear()
            teams.clear()
        }
    }

    private func savePlecVaultPath(_ path: String) throws {
        try saveVaultPath(path: path)
    }

    private func apply(_ batch: [VaultChange]) {
        var changedObjects: Set<String> = []
        var objectsChanged = false
        var boardsChanged = false
        var trashChanged = false
        var activityChanged = false
        for change in batch {
            switch change {
            case .objectChanged(let id):
                changedObjects.insert(id)
                objectsChanged = true
            case .objectRemoved(let id):
                objectsChanged = true
                if selectedObjectID == id {
                    selectedObjectID = nil
                }
                forgetLocations(ofObject: id)
            case .boardChanged:
                boardsChanged = true
            case .boardRemoved(let path):
                boardsChanged = true
                if selection == .board(path) {
                    selection = .home
                }
                forgetLocations(ofBoard: path)
            case .trashChanged:
                trashChanged = true
            case .indexRebuilt, .spaceChanged:
                objectsChanged = true
                boardsChanged = true
                trashChanged = true
            case .activityChanged:
                activityChanged = true
            }
        }
        changedObjectIDs = changedObjects
        if objectsChanged {
            objectsVersion += 1
            projectMemory.refresh()
        }
        if boardsChanged {
            boardsVersion += 1
        }
        if trashChanged {
            trashVersion += 1
        }
        if activityChanged {
            Task {
                await agentActivity.refresh()
            }
        }
        Task {
            await refreshSidebar()
        }
    }

    func refreshSidebar() async {
        guard let client else {
            return
        }
        do {
            let snapshot = try await client.perform { workspace in
                SidebarSnapshot(
                    counts: try workspace.counts(),
                    boards: try workspace.listBoards(),
                    tags: try workspace.listTags(),
                    types: workspace.typeDefinitions(),
                    typeCounts: try workspace.typeCounts(),
                    status: workspace.space()
                )
            }
            guard self.client?.workspace === client.workspace else {
                return
            }
            adopt(snapshot)
        } catch {
            alertMessage = describe(error)
        }
    }

    private func adopt(_ snapshot: SidebarSnapshot) {
        counts = snapshot.counts
        boards = snapshot.boards
        tags = snapshot.tags
        if spaceTypes != snapshot.types {
            spaceTypes = snapshot.types
            typeCatalog = TypeCatalog(definitions: snapshot.types)
        }
        let counted = Dictionary(snapshot.typeCounts.map { ($0.objectType, $0.count) }) { first, _ in first }
        if typeCounts != counted {
            typeCounts = counted
        }
        if spaceStatus != snapshot.status {
            spaceStatus = snapshot.status
        }
        if case .tag(let tag) = selection, !tags.contains(where: { $0.tag == tag }) {
            selection = typeCatalog.visibleTypes.first.map(SidebarSelection.objects) ?? .home
        }
        if case .objects(let type) = selection, !typeCatalog.contains(type) {
            selectedObjectID = nil
            selection = .home
        }
    }

    func count(for type: ObjectType) -> UInt64 {
        typeCounts[type] ?? 0
    }

    func requestListSearchFocus() {
        listSearchFocusToken += 1
    }

    func select(type: ObjectType) {
        if selection != .objects(type) {
            selectedObjectID = nil
        }
        selection = .objects(type)
    }

    func createItemForCurrentSection() async {
        switch selection {
        case .objects(let type):
            await createObject(of: type)
        case .board:
            await createBoard()
        case .home, .tag, .activity, .trash, .none:
            isNewItemChooserPresented = true
        }
    }

    func createObject(of type: ObjectType, title: String? = nil) async {
        guard let client else {
            return
        }
        guard let title else {
            startNewObject(of: type)
            return
        }
        let draft = ObjectDraft(
            objectType: type,
            title: title,
            fields: [],
            tags: [],
            body: ""
        )
        do {
            let created = try await client.perform { try $0.createObject(draft: draft) }
            selection = .objects(type)
            selectedObjectID = created.id
            titleFocusToken += 1
        } catch {
            alertMessage = describe(error)
        }
    }

    private(set) var newObjects: [String: NewObjectRequest] = [:]

    private func startNewObject(of type: ObjectType) {
        let id = UUID().uuidString.lowercased()
        newObjects[id] = NewObjectRequest(objectType: type, fields: fields(for: type))
        selection = .objects(type)
        selectedObjectID = id
        titleFocusToken += 1
    }

    func newObjectRequest(for id: String) -> NewObjectRequest? {
        newObjects[id]
    }

    func newObjectWasSaved(_ id: String) {
        newObjects[id] = nil
    }

    func discardNewObject(_ id: String) {
        newObjects[id]?.cancel()
        newObjects[id] = nil
        if selectedObjectID == id {
            selectedObjectID = nil
        }
        forgetLocations(ofObject: id)
    }

    func createBoard() async {
        let existing = Set(boards.map { $0.name.lowercased() })
        let base = String(localized: "Untitled board")
        let name = ([base] + (2...99).map { "\(base) \($0)" })
            .first { !existing.contains($0.lowercased()) } ?? base
        await createBoard(named: name)
    }

    func createBoard(named name: String) async {
        guard let client else {
            return
        }
        do {
            let board = try await client.perform { try $0.createBoard(name: name, sections: []) }
            await refreshSidebar()
            selection = .board(board.path)
        } catch {
            alertMessage = describe(error)
        }
    }

    func open(objectID: String) async {
        guard let client else {
            return
        }
        do {
            let detail = try await client.perform { try $0.getObject(id: objectID) }
            reveal(objectID: detail.id, of: detail.objectType)
        } catch {
            alertMessage = describe(error)
        }
    }

    func fetchPDFs(of paperIDs: [String]) {
        guard !paperIDs.isEmpty else {
            return
        }
        let downloads = pdfDownloads
        Task {
            await downloads.enqueue(paperIDs)
        }
    }

    enum LinkOpening: Equatable {
        case opened
        case missing(String)
        case failed
    }

    @discardableResult
    func openLink(target: String) async -> LinkOpening {
        guard let client else {
            return .failed
        }
        do {
            let resolved = try await client.perform { try $0.resolveLink(target: target) }
            guard let resolved else {
                return .missing(target.split(separator: "/").last.map(String.init) ?? target)
            }
            reveal(objectID: resolved.id, of: resolved.objectType)
            return .opened
        } catch {
            alertMessage = describe(error)
            return .failed
        }
    }

    func trashObject(id: String) async {
        if newObjects[id] != nil {
            discardNewObject(id)
            return
        }
        guard let client else {
            return
        }
        do {
            _ = try await client.perform { try $0.trashObject(id: id) }
            if selectedObjectID == id {
                selectedObjectID = nil
            }
        } catch {
            alertMessage = describe(error)
        }
    }

    func trashSelection() async {
        switch selection {
        case .board(let path):
            guard let client else {
                return
            }
            do {
                _ = try await client.perform { try $0.trashBoard(board: path) }
                selection = .home
            } catch {
                alertMessage = describe(error)
            }
        default:
            if let selectedObjectID {
                await trashObject(id: selectedObjectID)
            }
        }
    }

    func report(_ outcome: ObjectEditorModel.LeavingOutcome) {
        switch outcome {
        case .nothingPending, .saved:
            break
        case .keptAsCopy(let title, nil):
            alertMessage = String(
                localized: "The note was changed elsewhere while you were editing it, so your version was saved as a separate note, “\(title)”."
            )
        case .keptAsCopy(let title, let reason?):
            alertMessage = String(
                localized: "Your changes could not be saved into the note, so they were saved as a separate note, “\(title)”."
            ) + " " + reason
        case .failed(let message):
            alertMessage = message
        }
    }

    var canTrashSelection: Bool {
        if case .board = selection {
            return true
        }
        return selectedObjectID != nil && selection != .trash
    }

    func linkSuggestions(for query: String) async -> [LinkSuggestion] {
        guard let client else {
            return []
        }
        let found = try? await client.perform { try $0.suggest(text: query, limit: 8) }
        let catalog = typeCatalog
        return (found ?? []).map {
            LinkSuggestion(
                id: $0.id,
                title: $0.title,
                linkTarget: $0.linkTarget,
                objectType: $0.objectType,
                appearance: catalog.appearance(of: $0.objectType)
            )
        }
    }
}

nonisolated struct SidebarSnapshot: Sendable {
    let counts: VaultCounts
    let boards: [BoardSummary]
    let tags: [TagCount]
    let types: [TypeDefinition]
    let typeCounts: [TypeCount]
    let status: SpaceStatus
}

nonisolated struct SpaceRegistry: Sendable {
    var newFolder: @Sendable (String) -> String
    var register: @Sendable (String, String) throws -> Void
    var saveCurrent: @Sendable (String) throws -> Void

    static let live = SpaceRegistry(
        newFolder: { newSpaceFolder(name: $0) },
        register: { try registerSpace(name: $0, path: $1) },
        saveCurrent: { try saveVaultPath(path: $0) }
    )
}
