import AppKit
import Observation
import PDFKit
import PlecCore

struct ReaderOutlineItem: Identifiable {
    let id: Int
    let title: String
    let pageIndex: Int?
    let point: CGPoint?
    let children: [ReaderOutlineItem]?

    static func items(from document: PDFDocument) -> [ReaderOutlineItem] {
        guard let root = document.outlineRoot else {
            return []
        }
        var counter = 0
        func build(_ node: PDFOutline) -> [ReaderOutlineItem] {
            (0..<node.numberOfChildren).compactMap { index in
                guard let child = node.child(at: index) else {
                    return nil
                }
                counter += 1
                let id = counter
                let destination = child.destination
                let nested = build(child)
                return ReaderOutlineItem(
                    id: id,
                    title: child.label ?? "",
                    pageIndex: destination?.page.map { document.index(for: $0) },
                    point: destination?.point,
                    children: nested.isEmpty ? nil : nested
                )
            }
        }
        return build(root)
    }
}

struct ReaderMessage: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

struct ReaderNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let symbol: String
}

@Observable
final class ReaderModel {
    enum Phase: Equatable {
        case loading
        case ready
        case noFile
        case missing(path: String)
        case notPDF(name: String)
        case locked
        case unavailable
    }

    enum Presentation {
        case window
        case embedded
    }

    enum SidebarMode: String, CaseIterable, Identifiable {
        case thumbnails
        case outline
        case highlights

        var id: String { rawValue }

        var title: String {
            switch self {
            case .thumbnails: ReaderStrings.Sidebar.thumbnails
            case .outline: ReaderStrings.Sidebar.outline
            case .highlights: ReaderStrings.Sidebar.highlights
            }
        }

        var symbol: String {
            switch self {
            case .thumbnails: "square.grid.2x2"
            case .outline: "list.bullet.indent"
            case .highlights: "highlighter"
            }
        }
    }

    private enum Keys {
        static let color = "reader.highlightColor"
        static let sidebarMode = "reader.sidebarMode"
        static let sidebarVisible = "reader.sidebarVisible"
    }

    let objectID: String
    let presentation: Presentation
    let pdfView = ReaderPDFView()
    private let client: VaultClient
    private let defaults: UserDefaults
    private let positions: ReaderPositionStore
    private let router: ReaderNoteRouter

    private(set) var phase: Phase = .loading
    private(set) var title = ""
    private(set) var fileURL: URL?
    private(set) var document: PDFDocument?
    private(set) var pageIndex = 0
    private(set) var pageCount = 0
    private(set) var hasTextLayer = true
    private(set) var canAnnotate = true
    private(set) var canCopy = true
    private(set) var hasSelection = false
    private(set) var isFitWidth = true
    private(set) var highlights: [ReaderHighlight] = []
    private(set) var outline: [ReaderOutlineItem] = []
    private(set) var passwordFailed = false
    private(set) var matches: [PDFSelection] = []
    private(set) var matchIndex: Int?
    private(set) var notice: ReaderNotice?
    private(set) var findFocusToken = 0
    private(set) var pageFieldFocusToken = 0
    private(set) var pendingSave: Task<Void, Never>?
    var failure: ReaderMessage?
    var isFindVisible = false
    var findQuery = "" {
        didSet {
            if findQuery != oldValue {
                scheduleFind()
            }
        }
    }
    var selectedHighlightID: ObjectIdentifier?
    var highlightColor: HighlightColor {
        didSet {
            defaults.set(highlightColor.rawValue, forKey: Keys.color)
        }
    }
    var sidebarMode: SidebarMode {
        didSet {
            defaults.set(sidebarMode.rawValue, forKey: Keys.sidebarMode)
        }
    }
    var isSidebarVisible: Bool {
        didSet {
            defaults.set(isSidebarVisible, forKey: Keys.sidebarVisible)
        }
    }

    private var relativePath = ""
    private var lockedDocument: PDFDocument?
    private var fingerprint: FileFingerprint?
    private var savesInFlight = 0
    private var noticeTask: Task<Void, Never>?
    private var findTask: Task<Void, Never>?

    init(
        objectID: String,
        client: VaultClient,
        defaults: UserDefaults = .standard,
        router: ReaderNoteRouter = .shared,
        presentation: Presentation = .window
    ) {
        self.objectID = objectID
        self.presentation = presentation
        self.client = client
        self.defaults = defaults
        self.positions = ReaderPositionStore(defaults: defaults)
        self.router = router
        highlightColor = defaults.string(forKey: Keys.color).flatMap(HighlightColor.init(rawValue:)) ?? .yellow
        sidebarMode = defaults.string(forKey: Keys.sidebarMode).flatMap(SidebarMode.init(rawValue:)) ?? .thumbnails
        isSidebarVisible = defaults.object(forKey: Keys.sidebarVisible) as? Bool ?? false
        connectView()
    }

    var canHighlightSelection: Bool {
        canAnnotate && hasTextLayer && hasSelection
    }

    var canQuoteSelection: Bool {
        canCopy && hasTextLayer && hasSelection
    }

    var selectedHighlight: ReaderHighlight? {
        highlights.first { $0.id == selectedHighlightID }
    }

    var banner: String? {
        guard phase == .ready else {
            return nil
        }
        if !hasTextLayer {
            return ReaderStrings.Banners.noTextLayer
        }
        if !canCopy {
            return ReaderStrings.Banners.noCopying
        }
        if !canAnnotate {
            return ReaderStrings.Banners.readOnly
        }
        return nil
    }

    private func connectView() {
        pdfView.takesFocusWhenShown = presentation == .window
        pdfView.handlesKeysOnlyWhenFocused = presentation == .embedded
        pdfView.pageChangeHandler = { [weak self] in
            self?.pageDidChange()
        }
        pdfView.selectionChangeHandler = { [weak self] in
            self?.selectionDidChange()
        }
        pdfView.scaleChangeHandler = { [weak self] in
            guard let self else {
                return
            }
            isFitWidth = pdfView.autoScales
        }
        pdfView.becameKeyHandler = { [weak self] in
            self?.checkForOutsideChanges()
        }
        pdfView.keyHandler = { [weak self] event in
            self?.handleKey(event) ?? false
        }
        pdfView.highlightClickHandler = { [weak self] annotation, page, point in
            self?.showMenu(for: annotation, on: page, at: point)
        }
        pdfView.contextItemsProvider = { [weak self] annotation, page in
            self?.contextItems(for: annotation, on: page) ?? []
        }
    }

    func stop() {
        findTask?.cancel()
        noticeTask?.cancel()
        pdfView.undoManager?.removeAllActions(withTarget: self)
        pdfView.teardown()
    }

    func load() async {
        let objectID = objectID
        let detail: ObjectDetail
        do {
            detail = try await client.perform { try $0.getObject(id: objectID) }
        } catch {
            phase = .unavailable
            return
        }
        title = detail.title
        let relative = (detail.fields.text("pdf") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !relative.isEmpty else {
            phase = .noFile
            return
        }
        let url = URL(fileURLWithPath: client.workspace.absolutePath(relative: relative)).resolvingSymlinksInPath()
        relativePath = relative
        fileURL = url
        await open(url, keepingPage: nil)
    }

    func objectMayHaveChanged() async {
        switch phase {
        case .noFile, .missing, .notPDF, .unavailable:
            await load()
        case .loading, .ready, .locked:
            let objectID = objectID
            if let detail = try? await client.perform({ try $0.getObject(id: objectID) }) {
                title = detail.title
            }
        }
    }

    private func open(_ url: URL, keepingPage: Int?) async {
        switch await ReaderFile.read(url) {
        case .missing:
            phase = .missing(path: relativePath.isEmpty ? url.lastPathComponent : relativePath)
        case .unreadable:
            phase = .notPDF(name: url.lastPathComponent)
        case .loaded(let data, let fingerprint):
            guard let document = PDFDocument(data: data), document.pageCount > 0 || document.isLocked else {
                phase = .notPDF(name: url.lastPathComponent)
                return
            }
            self.fingerprint = fingerprint
            if document.isLocked {
                lockedDocument = document
                phase = .locked
                return
            }
            present(document, keepingPage: keepingPage)
        }
    }

    func unlock(with password: String) {
        guard let lockedDocument else {
            return
        }
        guard lockedDocument.unlock(withPassword: password) else {
            passwordFailed = true
            return
        }
        self.lockedDocument = nil
        passwordFailed = false
        present(lockedDocument, keepingPage: nil)
    }

    private func present(_ document: PDFDocument, keepingPage: Int?) {
        self.document = document
        pageCount = document.pageCount
        canAnnotate = !document.isEncrypted && document.allowsCommenting
        canCopy = document.allowsCopying
        hasTextLayer = Self.hasTextLayer(document)
        outline = ReaderOutlineItem.items(from: document)
        matches = []
        matchIndex = nil
        let start = keepingPage ?? positions.lastPage(for: objectID, pageCount: document.pageCount)
        pageIndex = start
        pdfView.display(document, startingAt: start)
        isFitWidth = true
        refreshHighlights()
        phase = .ready
    }

    static func hasTextLayer(_ document: PDFDocument, sampling limit: Int = 40) -> Bool {
        for index in 0..<min(document.pageCount, limit) {
            if let text = document.page(at: index)?.string, text.contains(where: { !$0.isWhitespace }) {
                return true
            }
        }
        return false
    }

    private func pageDidChange() {
        guard pdfView.pendingPageIndex == nil, let document, let page = pdfView.currentPage else {
            return
        }
        pageIndex = document.index(for: page)
        positions.remember(pageIndex, for: objectID)
    }

    private func selectionDidChange() {
        let text = pdfView.currentSelection?.string ?? ""
        hasSelection = text.contains { !$0.isWhitespace }
    }

    func go(toPageNumber number: Int) {
        guard let document, pageCount > 0 else {
            return
        }
        let index = min(max(number, 1), pageCount) - 1
        if let page = document.page(at: index) {
            pdfView.go(to: page)
        }
        pdfView.window?.makeFirstResponder(pdfView)
    }

    func focusPageField() {
        pageFieldFocusToken += 1
    }

    func zoomIn() {
        pdfView.zoomIn(nil)
        isFitWidth = pdfView.autoScales
    }

    func zoomOut() {
        pdfView.zoomOut(nil)
        isFitWidth = pdfView.autoScales
    }

    func fitWidth() {
        pdfView.autoScales = true
        isFitWidth = true
    }

    func actualSize() {
        pdfView.autoScales = false
        pdfView.scaleFactor = 1
        isFitWidth = false
    }

    func toggleSidebar() {
        isSidebarVisible.toggle()
    }

    func reveal(_ highlight: ReaderHighlight) {
        guard let page = document?.page(at: highlight.pageIndex) else {
            return
        }
        let bounds = highlight.annotation.bounds
        let pageHeight = page.bounds(for: pdfView.displayBox).height
        let top = min(bounds.maxY + 72, pageHeight)
        pdfView.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: top)))
    }

    func reveal(_ item: ReaderOutlineItem) {
        guard let index = item.pageIndex, let page = document?.page(at: index) else {
            return
        }
        if let point = item.point, point.y.isFinite, point.x.isFinite {
            pdfView.go(to: PDFDestination(page: page, at: point))
        } else {
            pdfView.go(to: page)
        }
    }

    func refreshHighlights() {
        guard let document else {
            highlights = []
            return
        }
        highlights = PDFHighlights.all(in: document)
        if let selectedHighlightID, !highlights.contains(where: { $0.id == selectedHighlightID }) {
            self.selectedHighlightID = nil
        }
    }

    func chooseHighlightColor(_ color: HighlightColor) {
        highlightColor = color
        if canHighlightSelection {
            highlightSelection()
        }
    }

    func highlightSelection() {
        guard canHighlightSelection, let document, let selection = pdfView.currentSelection else {
            return
        }
        guard fileIsCurrent() else {
            reloadAfterOutsideChange(notice: ReaderStrings.Notices.reloadedTryAgain)
            return
        }
        let placed = PDFHighlights.make(from: selection, color: highlightColor, in: document)
        guard !placed.isEmpty else {
            return
        }
        pdfView.clearSelection()
        insert(placed)
    }

    func remove(_ highlight: ReaderHighlight) {
        guard canAnnotate, let page = highlight.annotation.page ?? document?.page(at: highlight.pageIndex) else {
            return
        }
        guard fileIsCurrent() else {
            reloadAfterOutsideChange(notice: ReaderStrings.Notices.reloadedTryAgain)
            return
        }
        remove([PlacedAnnotation(annotation: highlight.annotation, page: page)])
    }

    func recolor(_ highlight: ReaderHighlight, to color: HighlightColor) {
        guard canAnnotate, let page = highlight.annotation.page ?? document?.page(at: highlight.pageIndex) else {
            return
        }
        guard fileIsCurrent() else {
            reloadAfterOutsideChange(notice: ReaderStrings.Notices.reloadedTryAgain)
            return
        }
        highlightColor = color
        paint(PlacedAnnotation(annotation: highlight.annotation, page: page), with: color.nsColor)
    }

    private func insert(_ placed: [PlacedAnnotation]) {
        for item in placed {
            item.page.addAnnotation(item.annotation)
        }
        registerUndo(named: ReaderStrings.Toolbar.highlight) { model in
            model.remove(placed)
        }
        annotationsChanged(on: placed.map(\.page))
    }

    private func remove(_ placed: [PlacedAnnotation]) {
        for item in placed {
            item.page.removeAnnotation(item.annotation)
        }
        registerUndo(named: ReaderStrings.Menu.removeHighlight) { model in
            model.insert(placed)
        }
        annotationsChanged(on: placed.map(\.page))
    }

    private func paint(_ placed: PlacedAnnotation, with color: NSColor) {
        let previous = placed.annotation.color
        placed.annotation.color = color
        registerUndo(named: ReaderStrings.Menu.changeColor) { model in
            model.paint(placed, with: previous)
        }
        annotationsChanged(on: [placed.page])
    }

    private func registerUndo(named name: String, _ action: @escaping (ReaderModel) -> Void) {
        guard let undoManager = pdfView.undoManager else {
            return
        }
        undoManager.registerUndo(withTarget: self) { model in
            guard model.fileIsCurrent() else {
                model.reloadAfterOutsideChange(notice: ReaderStrings.Notices.reloadedTryAgain)
                return
            }
            action(model)
        }
        undoManager.setActionName(name)
    }

    private func annotationsChanged(on pages: [PDFPage]) {
        for page in pages {
            pdfView.annotationsChanged(on: page)
        }
        refreshHighlights()
        scheduleSave()
    }

    private func scheduleSave() {
        guard let document, let url = fileURL else {
            return
        }
        let previous = pendingSave
        savesInFlight += 1
        pendingSave = Task {
            await previous?.value
            await write(document, to: url)
            savesInFlight -= 1
        }
    }

    private func write(_ document: PDFDocument, to url: URL) async {
        guard self.document === document else {
            return
        }
        guard let data = document.dataRepresentation() else {
            failure = ReaderMessage(
                title: ReaderStrings.Failures.saveTitle,
                message: ReaderStrings.Failures.saveMessage(ReaderStrings.Failures.unreadableOutput)
            )
            return
        }
        let pages = document.pageCount
        let backup = backupURL()
        do {
            let written = try await Task.detached(priority: .userInitiated) {
                try PDFFileSaver.save(data, to: url, expectedPageCount: pages, backup: backup)
                return FileFingerprint.of(url)
            }.value
            fingerprint = written
        } catch {
            failure = ReaderMessage(
                title: ReaderStrings.Failures.saveTitle,
                message: ReaderStrings.Failures.saveMessage(error.localizedDescription)
            )
        }
    }

    func backupURL() -> URL? {
        guard !relativePath.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: client.workspace.backupPath(relative: relativePath))
    }

    private func fileIsCurrent() -> Bool {
        guard savesInFlight == 0, let url = fileURL else {
            return true
        }
        return FileFingerprint.of(url) == fingerprint
    }

    func checkForOutsideChanges() {
        guard phase == .ready, !fileIsCurrent() else {
            return
        }
        reloadAfterOutsideChange(notice: ReaderStrings.Notices.reloaded)
    }

    private func reloadAfterOutsideChange(notice message: String) {
        guard let url = fileURL else {
            return
        }
        pdfView.undoManager?.removeAllActions(withTarget: self)
        let page = pageIndex
        Task {
            await open(url, keepingPage: page)
            show(notice: message)
        }
    }

    func addSelectionToNote() async {
        guard canQuoteSelection, let document, let selection = pdfView.currentSelection,
            let page = selection.pages.first
        else {
            return
        }
        await addQuote(selection.string ?? "", pageIndex: document.index(for: page))
    }

    func addToNote(_ highlight: ReaderHighlight) async {
        guard canCopy else {
            return
        }
        await addQuote(highlight.text, pageIndex: highlight.pageIndex)
    }

    private func addQuote(_ text: String, pageIndex: Int) async {
        guard !QuoteFormatter.normalized(text).isEmpty else {
            return
        }
        let block = QuoteFormatter.block(text: text, pageNumber: pageIndex + 1)
        do {
            _ = try await NoteAppender(client: client, router: router).append(block, to: objectID)
            show(notice: ReaderStrings.Notices.quoteAdded, symbol: "checkmark")
        } catch {
            failure = ReaderMessage(title: ReaderStrings.Failures.quoteTitle, message: describe(error))
        }
    }

    func copyText(of highlight: ReaderHighlight) {
        guard canCopy else {
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(highlight.text, forType: .string)
    }

    private func show(notice message: String, symbol: String = "arrow.clockwise") {
        noticeTask?.cancel()
        notice = ReaderNotice(text: message, symbol: symbol)
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else {
                return
            }
            self?.notice = nil
        }
    }

    func showFind() {
        isFindVisible = true
        findFocusToken += 1
        if !findQuery.isEmpty, matches.isEmpty {
            runFind()
        }
    }

    func closeFind() {
        isFindVisible = false
        findTask?.cancel()
        matches = []
        matchIndex = nil
        pdfView.highlightedSelections = nil
        pdfView.window?.makeFirstResponder(pdfView)
    }

    private func scheduleFind() {
        findTask?.cancel()
        findTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else {
                return
            }
            self?.runFind()
        }
    }

    func runFind() {
        let query = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document, !query.isEmpty else {
            matches = []
            matchIndex = nil
            pdfView.highlightedSelections = nil
            return
        }
        let found = document.findString(query, withOptions: [.caseInsensitive, .diacriticInsensitive])
        for match in found {
            match.color = NSColor.findHighlightColor.withAlphaComponent(0.55)
        }
        matches = found
        pdfView.highlightedSelections = found
        guard !found.isEmpty else {
            matchIndex = nil
            return
        }
        let firstOnScreen = found.firstIndex { match in
            guard let page = match.pages.first else {
                return false
            }
            return document.index(for: page) >= pageIndex
        }
        matchIndex = firstOnScreen ?? 0
        showCurrentMatch()
    }

    func nextMatch() {
        guard !matches.isEmpty else {
            runFind()
            return
        }
        matchIndex = ((matchIndex ?? -1) + 1) % matches.count
        showCurrentMatch()
    }

    func previousMatch() {
        guard !matches.isEmpty else {
            runFind()
            return
        }
        matchIndex = ((matchIndex ?? 0) - 1 + matches.count) % matches.count
        showCurrentMatch()
    }

    private func showCurrentMatch() {
        guard let matchIndex, matches.indices.contains(matchIndex) else {
            return
        }
        let match = matches[matchIndex]
        pdfView.setCurrentSelection(match, animate: true)
        pdfView.go(to: match)
    }

    var findStatus: String {
        let query = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return ""
        }
        guard let matchIndex, !matches.isEmpty else {
            return ReaderStrings.Find.noMatches
        }
        return ReaderStrings.Find.position(matchIndex + 1, of: matches.count)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard phase == .ready else {
            return false
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let editingText = pdfView.window?.firstResponder is NSTextView
        switch (flags, key) {
        case ([.command], "f"):
            showFind()
        case ([.command], "g"):
            if isFindVisible || !matches.isEmpty {
                nextMatch()
            } else {
                showFind()
            }
        case ([.command, .shift], "g"):
            if isFindVisible || !matches.isEmpty {
                previousMatch()
            } else {
                showFind()
            }
        case ([.command, .control], "h"):
            highlightSelection()
        case ([.command, .control], "n"):
            Task {
                await addSelectionToNote()
            }
        case ([.command, .option], "g"):
            focusPageField()
        case ([.command], "="), ([.command, .shift], "="), ([.command], "+"), ([.command, .shift], "+"):
            zoomIn()
        case ([.command], "-"):
            zoomOut()
        case ([.command], "9"):
            fitWidth()
        case ([.command], "0"):
            actualSize()
        case ([.command, .option], "s"):
            guard presentation == .window else {
                return false
            }
            toggleSidebar()
        case ([.command], "\u{7F}"):
            guard presentation == .window, !editingText else {
                return false
            }
            if let selectedHighlight, sidebarMode == .highlights, isSidebarVisible {
                remove(selectedHighlight)
            }
        case ([], "\u{1B}"):
            guard isFindVisible else {
                return false
            }
            closeFind()
        default:
            return false
        }
        return true
    }

    private func colorItems(current: HighlightColor?, action: @escaping (HighlightColor) -> Void) -> [NSMenuItem] {
        HighlightColor.allCases.map { color in
            ReaderMenuItem(color.title, image: color.swatch, state: color == current ? .on : .off) {
                action(color)
            }
        }
    }

    private func submenu(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        item.submenu = menu
        return item
    }

    private func highlightItems(for annotation: PDFAnnotation, on page: PDFPage) -> [NSMenuItem] {
        guard let document else {
            return []
        }
        let highlight = highlights.first { $0.annotation === annotation }
            ?? ReaderHighlight(
                annotation: annotation,
                pageIndex: document.index(for: page),
                text: PDFHighlights.text(of: annotation, on: page)
            )
        var items: [NSMenuItem] = []
        if canCopy, !highlight.text.isEmpty {
            items.append(
                ReaderMenuItem(ReaderStrings.Toolbar.addToNote) { [weak self] in
                    Task {
                        await self?.addToNote(highlight)
                    }
                }
            )
            items.append(
                ReaderMenuItem(ReaderStrings.Menu.copyText) { [weak self] in
                    self?.copyText(of: highlight)
                }
            )
        }
        if canAnnotate {
            if !items.isEmpty {
                items.append(.separator())
            }
            items.append(contentsOf: colorItems(current: HighlightColor.nearest(to: annotation.color)) { [weak self] color in
                self?.recolor(highlight, to: color)
            })
            items.append(.separator())
            items.append(
                ReaderMenuItem(ReaderStrings.Menu.removeHighlight) { [weak self] in
                    self?.remove(highlight)
                }
            )
        }
        return items
    }

    private func contextItems(for annotation: PDFAnnotation?, on page: PDFPage?) -> [NSMenuItem] {
        if let annotation, let page {
            return highlightItems(for: annotation, on: page)
        }
        var items: [NSMenuItem] = []
        if canHighlightSelection {
            items.append(
                ReaderMenuItem(ReaderStrings.Toolbar.highlight, key: "h", modifiers: [.command, .control]) { [weak self] in
                    self?.highlightSelection()
                }
            )
            items.append(
                submenu(
                    ReaderStrings.Menu.highlightColor,
                    items: colorItems(current: highlightColor) { [weak self] color in
                        self?.chooseHighlightColor(color)
                    }
                )
            )
        }
        if canQuoteSelection {
            items.append(
                ReaderMenuItem(ReaderStrings.Toolbar.addToNote, key: "n", modifiers: [.command, .control]) { [weak self] in
                    Task {
                        await self?.addSelectionToNote()
                    }
                }
            )
        }
        return items
    }

    private func showMenu(for annotation: PDFAnnotation, on page: PDFPage, at point: CGPoint) {
        let items = highlightItems(for: annotation, on: page)
        guard !items.isEmpty else {
            return
        }
        let menu = NSMenu()
        items.forEach(menu.addItem)
        menu.popUp(positioning: nil, at: point, in: pdfView)
    }
}
