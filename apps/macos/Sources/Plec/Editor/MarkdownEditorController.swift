import AppKit
import PlecCore
import SwiftUI

enum MarkdownHit {
    case checkbox(lineLocation: Int)
    case wikilink(target: String, isRendered: Bool)
    case link(destination: String)
    case tableCell(location: Int)
}

final class MarkdownEditorController: NSObject {
    let textView: MarkdownTextView
    let contentStorage: NSTextContentStorage
    let layoutManager: NSTextLayoutManager

    var onTextChange: ((String) -> Void)?
    var linkSuggestions: (@Sendable (String) async -> [LinkSuggestion])?
    var onOpenLink: ((String) -> Void)?
    var onLinkRelation: ((String, RelationType) -> Void)? {
        didSet {
            let offers = onLinkRelation != nil
            if completion.model.offersRelations != offers {
                completion.model.offersRelations = offers
            }
        }
    }
    var focusRequest = 0
    var onImportImage: ((ImageImport) async -> String?)? {
        didSet {
            if (oldValue == nil) != (onImportImage == nil) { textView.updateDragTypeRegistration() }
        }
    }
    var imageBaseURL: URL? {
        get { imageStore.baseURL }
        set {
            guard newValue != imageStore.baseURL else { return }
            imageStore.baseURL = newValue
            invalidate(lines: lines(containing: "!["))
        }
    }
    let imageStore = MarkdownImageStore()
    private(set) var pendingImport: Task<Void, Never>?

    private let theme = MarkdownTheme.shared
    private let styler = MarkdownStyler()
    private let completion = LinkCompletionPopup()
    private let undoManager = UndoManager()
    private(set) var structure = MarkdownStructure()
    private var revealKeys: [Int: [Int]] = [:]
    private var pendingLines = IndexSet()
    private var isEditingText = false
    private var deferredWorkScheduled = false
    private var isPerformingDeferredWork = false
    private var typedSinceDeferredWork = false
    private var lastPublishedText = ""
    private var mirroredText = ""
    private var dirtyLayoutRange: NSRange?
    private var dismissedAnchor: Int?
    private var suggestionGeneration = 0
    private var suggestionTask: Task<Void, Never>?
    private var scrollObserver: NSObjectProtocol?
    private let maximumRevealedLines = 400
    private let exactLayoutLineLimit = 800
    private var layoutIsStale = false
    private var staleLayoutStart: Int?
    private var extentCheckScheduled = false
    private var pendingLineDelta = 0
    private var exactLayoutTask: Task<Void, Never>?

    override init() {
        contentStorage = NSTextContentStorage()
        layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: Metrics.pageWidth, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        layoutManager.textContainer = container
        textView = MarkdownTextView(
            frame: CGRect(x: 0, y: 0, width: Metrics.pageWidth, height: MarkdownTheme.shared.lineHeight),
            textContainer: container
        )
        super.init()
        contentStorage.delegate = self
        layoutManager.delegate = self
        contentStorage.textStorage?.delegate = self
        textView.delegate = self
        textView.controller = self
        configureTextView()
        completion.onPick = { [weak self] suggestion in
            self?.accept(suggestion)
        }
        imageStore.onUpdate = { [weak self] in
            guard let self else { return }
            self.invalidate(lines: self.lines(containing: "!["))
        }
    }

    private func configureTextView() {
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.drawsBackground = false
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainerInset = .zero
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = NSSpellChecker.isAutomaticSpellingCorrectionEnabled
        textView.isAutomaticTextCompletionEnabled = NSSpellChecker.isAutomaticTextCompletionEnabled
        textView.usesFindPanel = true
        textView.displaysLinkToolTips = false
        textView.font = theme.bodyFont
        textView.textColor = theme.textColor
        textView.defaultParagraphStyle = theme.bodyParagraphStyle
        textView.typingAttributes = theme.typingAttributes
        textView.placeholder = String(localized: "Start writing. Type [[ to link another object.", table: "Editor")
        textView.setAccessibilityLabel(String(localized: "Body", table: "Editor"))
    }

    func setText(_ text: String) {
        guard text != lastPublishedText, text != mirroredText else {
            lastPublishedText = text
            return
        }
        if contentStorage.textStorage?.length ?? 0 == 0 {
            loadInitialText(text)
        } else {
            replaceFromOutside(with: text)
        }
    }

    private func loadInitialText(_ text: String) {
        guard let storage = contentStorage.textStorage else { return }
        structure = MarkdownStructure(text)
        contentStorage.performEditingTransaction {
            storage.setAttributedString(NSAttributedString(string: text, attributes: theme.typingAttributes))
        }
        mirroredText = text
        lastPublishedText = text
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        undoManager.removeAllActions()
        revealKeys = [:]
        updateReveal()
        updateHeight(fullLayout: true)
        textView.needsDisplay = true
    }

    private func replaceFromOutside(with text: String) {
        guard let storage = contentStorage.textStorage else { return }
        let old = storage.string as NSString
        let new = text as NSString
        let difference = Self.difference(from: old, to: new)
        let insertion = new.substring(with: difference.inserted)
        let selection = textView.selectedRange()
        let delta = difference.inserted.length - difference.removed.length
        completion.close()
        contentStorage.performEditingTransaction {
            storage.replaceCharacters(
                in: difference.removed,
                with: NSAttributedString(string: insertion, attributes: theme.typingAttributes)
            )
        }
        func map(_ position: Int) -> Int {
            if position <= difference.removed.location { return position }
            if position >= NSMaxRange(difference.removed) { return position + delta }
            return min(position, NSMaxRange(difference.inserted))
        }
        let start = min(map(selection.location), new.length)
        let end = min(max(start, map(NSMaxRange(selection))), new.length)
        textView.setSelectedRange(NSRange(location: start, length: end - start))
        undoManager.removeAllActions()
        mirroredText = text
        lastPublishedText = text
        markLayoutDirty(difference.inserted)
        let affected = structure.lineIndices(intersecting: NSRange(location: difference.inserted.location, length: difference.inserted.length))
        pendingLines.formUnion(IndexSet(integersIn: affected.lowerBound...affected.upperBound))
        revealKeys = [:]
        flushPendingLines()
        updateReveal()
        updateHeight()
        textView.needsDisplay = true
    }

    static func difference(from old: NSString, to new: NSString) -> (removed: NSRange, inserted: NSRange) {
        let oldLength = old.length
        let newLength = new.length
        let limit = min(oldLength, newLength)
        var prefix = 0
        let chunk = 4096
        var oldBuffer = [UInt16](repeating: 0, count: chunk)
        var newBuffer = [UInt16](repeating: 0, count: chunk)
        while prefix < limit {
            let length = min(chunk, limit - prefix)
            old.getCharacters(&oldBuffer, range: NSRange(location: prefix, length: length))
            new.getCharacters(&newBuffer, range: NSRange(location: prefix, length: length))
            var index = 0
            while index < length, oldBuffer[index] == newBuffer[index] { index += 1 }
            prefix += index
            if index < length { break }
        }
        var suffix = 0
        while suffix < limit - prefix {
            let length = min(chunk, limit - prefix - suffix)
            old.getCharacters(&oldBuffer, range: NSRange(location: oldLength - suffix - length, length: length))
            new.getCharacters(&newBuffer, range: NSRange(location: newLength - suffix - length, length: length))
            var index = 0
            while index < length, oldBuffer[length - 1 - index] == newBuffer[length - 1 - index] { index += 1 }
            suffix += index
            if index < length { break }
        }
        return (
            NSRange(location: prefix, length: oldLength - prefix - suffix),
            NSRange(location: prefix, length: newLength - prefix - suffix)
        )
    }

    private func updateMirror(storage: NSTextStorage, editedRange: NSRange, changeInLength delta: Int) {
        let source = storage.string as NSString
        let oldRange = NSRange(location: editedRange.location, length: editedRange.length - delta)
        if let range = Range(oldRange, in: mirroredText) {
            mirroredText.replaceSubrange(range, with: source.substring(with: editedRange))
        } else {
            mirroredText = String(storage.string)
            mirroredText.makeContiguousUTF8()
        }
    }

    var currentText: String { mirroredText }

    private func storageUnits() -> [UInt16] {
        guard let storage = contentStorage.textStorage else { return [] }
        let string = storage.string as NSString
        var buffer = [UInt16](repeating: 0, count: string.length)
        string.getCharacters(&buffer, range: NSRange(location: 0, length: string.length))
        return buffer
    }

    private func refreshStructureIfStale() {
        guard let storage = contentStorage.textStorage, structure.length != storage.length else { return }
        structure.rebuild(units: storageUnits())
    }

    private func lineUnits(_ index: Int) -> [UInt16] {
        guard let storage = contentStorage.textStorage else { return [] }
        return MarkdownEditing.units(of: storage.string as NSString, in: structure.contentRange(ofLine: index))
    }

    private func publishText() {
        let text = mirroredText
        lastPublishedText = text
        onTextChange?(text)
    }

    func paragraph(for range: NSRange) -> NSTextParagraph? {
        guard let storage = contentStorage.textStorage, NSMaxRange(range) <= storage.length else { return nil }
        refreshStructureIfStale()
        let string = (storage.string as NSString).substring(with: range)
        let lineIndex = structure.lineIndex(containing: range.location)
        let content = NSIntersectionRange(structure.contentRange(ofLine: lineIndex), range)
        let contentLength = content.location == range.location ? content.length : 0
        var input = MarkdownParagraphInput(
            string: string,
            contentLength: contentLength,
            context: structure.contexts[lineIndex],
            selection: localSelection(forLine: lineIndex),
            isLastLine: lineIndex == structure.lineCount - 1 || (lineIndex == structure.lineCount - 2 && structure.contentRange(ofLine: lineIndex + 1).length == 0),
            mathBlock: mathBlock(aroundLine: lineIndex),
            appearance: textView.effectiveAppearance
        )
        input.containerWidth = containerWidth
        input.images = imageStore
        if let block = structure.tableBlockLines(around: lineIndex) {
            input.table = MarkdownTableRowInput(
                source: tableSource(block),
                lineOffset: lineIndex - block.lowerBound,
                isLastLine: lineIndex == block.upperBound
            )
        }
        return NSTextParagraph(attributedString: styler.attributedParagraph(input))
    }

    private var containerWidth: CGFloat {
        let width = layoutManager.textContainer?.size.width ?? Metrics.pageWidth
        return width > 1 && width < 100_000 ? width : Metrics.pageWidth
    }

    private func tableSource(_ block: ClosedRange<Int>) -> String {
        guard let storage = contentStorage.textStorage else { return "" }
        let start = structure.contentRange(ofLine: block.lowerBound).location
        let end = NSMaxRange(structure.contentRange(ofLine: block.upperBound))
        return (storage.string as NSString).substring(with: NSRange(location: start, length: end - start))
    }

    func lines(containing needle: String) -> IndexSet {
        guard let storage = contentStorage.textStorage, storage.length > 0 else { return [] }
        refreshStructureIfStale()
        let text = storage.string as NSString
        var lines = IndexSet()
        var searchStart = 0
        while searchStart < text.length {
            let found = text.range(of: needle, options: .literal, range: NSRange(location: searchStart, length: text.length - searchStart))
            guard found.location != NSNotFound else { break }
            let line = structure.lineIndex(containing: found.location)
            lines.insert(line)
            searchStart = max(NSMaxRange(structure.fullRange(ofLine: line)), found.location + 1)
        }
        return lines
    }

    private var tableLines: IndexSet {
        refreshStructureIfStale()
        return IndexSet(structure.contexts.indices.filter { structure.contexts[$0].isTable })
    }

    private func selectionTouchedLines() -> [Int] {
        guard let storage = contentStorage.textStorage else { return [] }
        let selection = textView.selectedRange()
        guard NSMaxRange(selection) <= storage.length, structure.length == storage.length else { return [] }
        let lines = structure.lineIndices(intersecting: selection)
        var result: [Int]
        if lines.count > maximumRevealedLines {
            result = [lines.lowerBound, lines.upperBound]
        } else {
            result = Array(lines)
        }
        var expanded = Set(result)
        for line in result {
            if let block = structure.blockLines(around: line) {
                expanded.formUnion(block)
            }
        }
        result = expanded.sorted()
        return result
    }

    private func localSelection(forLine lineIndex: Int) -> NSRange? {
        let selection = textView.selectedRange()
        let touched = selectionTouchedLines()
        guard touched.contains(lineIndex) else { return nil }
        let lineRange = structure.fullRange(ofLine: lineIndex)
        let location = min(max(selection.location - lineRange.location, 0), lineRange.length)
        let end = min(max(NSMaxRange(selection) - lineRange.location, 0), lineRange.length)
        if selection.location < lineRange.location, structure.contexts[lineIndex].isMath {
            return NSRange(location: 0, length: 0)
        }
        return NSRange(location: location, length: end - location)
    }

    private func mathBlock(aroundLine lineIndex: Int) -> MarkdownMathBlock? {
        guard structure.contexts[lineIndex].isMath, let block = structure.mathBlockLines(around: lineIndex),
            let storage = contentStorage.textStorage
        else { return nil }
        let text = storage.string as NSString
        let start = structure.contentRange(ofLine: block.lowerBound)
        let end = structure.contentRange(ofLine: block.upperBound)
        let whole = text.substring(with: NSRange(location: start.location, length: NSMaxRange(end) - start.location))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var latex = whole
        if latex.hasPrefix("$$") { latex.removeFirst(2) }
        if latex.hasSuffix("$$") { latex.removeLast(2) }
        let touched = selectionTouchedLines()
        let isRevealed = block.contains { touched.contains($0) }
        return MarkdownMathBlock(latex: latex, isRevealed: isRevealed)
    }

    private func revealKey(forLine lineIndex: Int) -> [Int] {
        guard let local = localSelection(forLine: lineIndex) else { return [] }
        var key = [1]
        guard structure.contexts[lineIndex] == .text else { return key }
        let units = lineUnits(lineIndex)
        let line = MarkdownLineScanner.scan(units: units, start: 0, end: units.count, context: .text)
        if case .listItem(let item) = line.block {
            key.append(local.location <= item.contentStart ? 1 : 0)
        }
        for span in line.spans where span.isMath {
            let inside: Bool
            if local.length == 0 {
                inside = local.location > span.range.location && local.location < NSMaxRange(span.range)
            } else {
                inside = NSIntersectionRange(local, span.range).length > 0
            }
            key.append(inside ? 1 : 0)
        }
        return key
    }

    func updateReveal() {
        guard let storage = contentStorage.textStorage, structure.length == storage.length else { return }
        var newKeys: [Int: [Int]] = [:]
        for line in selectionTouchedLines() {
            newKeys[line] = revealKey(forLine: line)
        }
        var changed = IndexSet()
        for (line, key) in revealKeys where newKeys[line] != key && line < structure.lineCount {
            changed.insert(line)
        }
        for (line, key) in newKeys where revealKeys[line] != key {
            changed.insert(line)
        }
        revealKeys = newKeys
        invalidate(lines: changed)
    }

    var isInsideEdit: Bool {
        isEditingText || contentStorage.hasEditingTransaction
    }

    func invalidate(lines: IndexSet) {
        guard !lines.isEmpty else { return }
        pendingLines.formUnion(lines)
        if isInsideEdit || deferredWorkScheduled {
            scheduleDeferredWork()
        } else {
            flushPendingLines()
            if !isPerformingDeferredWork {
                updateHeight()
            }
        }
    }

    private func scheduleDeferredWork() {
        guard !deferredWorkScheduled else { return }
        deferredWorkScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                self?.performDeferredWork()
            }
        }
    }

    func performDeferredWork() {
        guard deferredWorkScheduled else { return }
        deferredWorkScheduled = false
        isEditingText = false
        guard !contentStorage.hasEditingTransaction else {
            scheduleDeferredWork()
            return
        }
        isPerformingDeferredWork = true
        flushPendingLines()
        updateReveal()
        let caretLine = structure.lineIndex(containing: textView.selectedRange().location)
        if (revealKeys[caretLine]?.count ?? 0) > 1 {
            invalidate(lines: IndexSet(integer: caretLine))
        }
        isPerformingDeferredWork = false
        updateHeight()
        if let range = textView.takePendingReveal() {
            textView.revealRange(range)
        }
        let typed = typedSinceDeferredWork
        typedSinceDeferredWork = false
        updateCompletion(afterTyping: typed)
    }

    private func flushPendingLines() {
        guard !pendingLines.isEmpty, let storage = contentStorage.textStorage else { return }
        let lines = pendingLines
        pendingLines = IndexSet()
        refreshStructureIfStale()
        for run in lines.rangeView {
            let first = max(0, run.lowerBound)
            let last = min(structure.lineCount - 1, run.upperBound - 1)
            guard first <= last else { continue }
            let start = structure.fullRange(ofLine: first).location
            let end = NSMaxRange(structure.fullRange(ofLine: last))
            let range = NSRange(location: start, length: min(end, storage.length) - start)
            guard range.length > 0 else { continue }
            contentStorage.performEditingTransaction {
                storage.edited(.editedAttributes, range: range, changeInLength: 0)
            }
            markLayoutDirty(range)
        }
    }

    func updateHeight(fullLayout: Bool = false) {
        if fullLayout || structure.lineCount <= exactLayoutLineLimit {
            ensureExactLayout()
            return
        }
        if let dirty = dirtyLayoutRange, let length = contentStorage.textStorage?.length {
            let location = min(dirty.location, length)
            if let range = textRange(for: NSRange(location: location, length: min(NSMaxRange(dirty), length) - location)) {
                layoutManager.ensureLayout(for: range)
            }
            staleLayoutStart = min(staleLayoutStart ?? location, location)
        }
        dirtyLayoutRange = nil
        if pendingLineDelta != 0 {
            textView.setContentHeight(max(theme.lineHeight, textView.contentHeight + CGFloat(pendingLineDelta) * theme.lineHeight))
            pendingLineDelta = 0
        }
        layoutIsStale = true
        scheduleExactLayout()
    }

    func ensureExactLayout() {
        exactLayoutTask?.cancel()
        exactLayoutTask = nil
        if let start = staleLayoutStart, structure.lineCount > exactLayoutLineLimit, let length = contentStorage.textStorage?.length,
            let range = textRange(for: NSRange(location: min(start, length), length: length - min(start, length)))
        {
            layoutManager.ensureLayout(for: range)
        } else {
            layoutManager.ensureLayout(for: layoutManager.documentRange)
        }
        staleLayoutStart = nil
        dirtyLayoutRange = nil
        pendingLineDelta = 0
        var bottom: CGFloat = 0
        layoutManager.enumerateTextLayoutFragments(
            from: layoutManager.documentRange.endLocation,
            options: [.reverse, .ensuresLayout, .ensuresExtraLineFragment]
        ) { fragment in
            bottom = fragment.layoutFragmentFrame.maxY
            return false
        }
        let height = ceil(max(bottom, theme.lineHeight)) + textView.textContainerInset.height * 2
        textView.setContentHeight(height)
        if layoutIsStale {
            layoutIsStale = false
            layoutManager.textViewportLayoutController.layoutViewport()
        }
        scheduleOnScreenExtentCheck()
    }

    private func scheduleExactLayout() {
        exactLayoutTask?.cancel()
        exactLayoutTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, !self.isInsideEdit else { return }
            self.ensureExactLayout()
        }
    }

    func caretRect(at location: Int) -> CGRect? {
        guard let textLocation = contentStorage.location(contentStorage.documentRange.location, offsetBy: location) else { return nil }
        var result: CGRect?
        layoutManager.enumerateTextSegments(in: NSTextRange(location: textLocation), type: .standard, options: [.rangeNotRequired]) {
            _, frame, _, _ in
            result = frame
            return false
        }
        guard var rect = result else { return nil }
        let origin = textView.textContainerOrigin
        rect.origin.x += origin.x
        rect.origin.y += origin.y
        rect.size.width = max(rect.width, 1)
        rect.size.height = max(rect.height, theme.lineHeight)
        return rect
    }

    private func markLayoutDirty(_ range: NSRange) {
        dirtyLayoutRange = dirtyLayoutRange.map { NSUnionRange($0, range) } ?? range
    }

    private func textRange(for range: NSRange) -> NSTextRange? {
        let documentStart = contentStorage.documentRange.location
        guard let start = contentStorage.location(documentStart, offsetBy: range.location),
            let end = contentStorage.location(start, offsetBy: range.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }

    func containerWidthDidChange() {
        var lines = tableLines
        lines.formUnion(self.lines(containing: "!["))
        if !lines.isEmpty {
            pendingLines.formUnion(lines)
            if !isInsideEdit { flushPendingLines() }
        }
        updateHeight(fullLayout: true)
    }

    func appearanceDidChange() {
        guard let storage = contentStorage.textStorage, storage.length > 0 else { return }
        let text = storage.string as NSString
        var lines = IndexSet()
        var searchStart = 0
        while searchStart < text.length {
            let found = text.range(of: "$", options: .literal, range: NSRange(location: searchStart, length: text.length - searchStart))
            guard found.location != NSNotFound else { break }
            let line = structure.lineIndex(containing: found.location)
            lines.insert(line)
            searchStart = NSMaxRange(structure.fullRange(ofLine: line))
        }
        for line in lines {
            if let block = structure.mathBlockLines(around: line) {
                lines.insert(integersIn: block)
            }
        }
        lines.formUnion(tableLines)
        lines.formUnion(self.lines(containing: "!["))
        invalidate(lines: lines)
        updateHeight()
    }

    func windowDidChange() {
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
            self.scrollObserver = nil
        }
        guard textView.window != nil else {
            closeCompletion()
            return
        }
        if let clip = textView.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.viewportDidScroll()
                }
            }
        }
        updateHeight()
    }

    func apply(_ edit: MarkdownTextEdit) {
        guard let storage = textView.textStorage else { return }
        let current = (storage.string as NSString).substring(with: edit.range)
        guard current != edit.replacement else {
            textView.setSelectedRange(edit.selection)
            return
        }
        textView.breakUndoCoalescing()
        textView.insertText(edit.replacement, replacementRange: edit.range)
        textView.breakUndoCoalescing()
        textView.setSelectedRange(edit.selection)
        textView.scrollRangeToVisible(edit.selection)
    }

    func toggleEmphasis(_ style: EmphasisStyle) {
        guard let storage = textView.textStorage else { return }
        let lineIndex = structure.lineIndex(containing: textView.selectedRange().location)
        guard structure.contexts.indices.contains(lineIndex), structure.contexts[lineIndex].allowsInlineMarkup else { return }
        apply(MarkdownEditing.toggleEmphasis(style, in: storage.string as NSString, selection: textView.selectedRange()))
    }

    var isSelectionInTable: Bool {
        guard let storage = textView.textStorage, structure.length == storage.length else { return false }
        let line = structure.lineIndex(containing: textView.selectedRange().location)
        return structure.contexts.indices.contains(line) && structure.contexts[line].isTable
    }

    @discardableResult
    func performTableCommand(_ command: MarkdownTableCommand) -> Bool {
        guard let storage = textView.textStorage else { return false }
        refreshStructureIfStale()
        let selection = textView.selectedRange()
        let line = structure.lineIndex(containing: selection.location)
        guard let block = MarkdownTableEditing.blockRange(in: structure, line: line),
            let edit = MarkdownTableEditing.perform(command, in: storage.string as NSString, block: block, selection: selection)
        else { return false }
        apply(edit)
        return true
    }

    func insertTable() {
        guard let storage = textView.textStorage else { return }
        apply(MarkdownTableEditing.insertTable(in: storage.string as NSString, selection: textView.selectedRange()))
    }

    func canImportImages(from pasteboard: NSPasteboard) -> Bool {
        onImportImage != nil && MarkdownImagePasteboard.hasImages(in: pasteboard)
    }

    @discardableResult
    func importImages(from pasteboard: NSPasteboard) -> Bool {
        guard let handler = onImportImage else { return false }
        let sources = MarkdownImagePasteboard.sources(in: pasteboard)
        guard !sources.isEmpty else { return false }
        let stamp = MarkdownImagePasteboard.stamp(for: Date())
        let pastedName = String(localized: "Pasted image", table: "Editor")
        pendingImport = Task { [weak self] in
            var paths: [String] = []
            for source in sources {
                let item = await Task.detached(priority: .userInitiated) {
                    MarkdownImagePasteboard.makeImport(source, stamp: stamp, pastedName: pastedName)
                }.value
                guard let item, let path = await handler(item), !path.isEmpty else { continue }
                paths.append(path)
            }
            guard let self, !paths.isEmpty else { return }
            self.insertImageMarkup(for: paths)
        }
        return true
    }

    private func insertImageMarkup(for paths: [String]) {
        guard let length = textView.textStorage?.length else { return }
        let markup = paths.map(MarkdownImagePath.markup(forPath:)).joined(separator: "\n")
        let selection = textView.selectedRange()
        let location = min(selection.location, length)
        let range = NSRange(location: location, length: min(selection.length, length - location))
        apply(
            MarkdownTextEdit(
                range: range,
                replacement: markup,
                selection: NSRange(location: range.location + (markup as NSString).length, length: 0)
            )
        )
    }

    func hit(at point: CGPoint) -> MarkdownHit? {
        let origin = textView.textContainerOrigin
        let containerPoint = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = layoutManager.textLayoutFragment(for: containerPoint) else { return nil }
        let frame = fragment.layoutFragmentFrame
        guard frame.minY <= containerPoint.y, containerPoint.y < frame.maxY else { return nil }
        let paragraphStart = contentStorage.offset(from: contentStorage.documentRange.location, to: fragment.rangeInElement.location)
        refreshStructureIfStale()
        let lineIndex = structure.lineIndex(containing: paragraphStart)
        let local = CGPoint(x: containerPoint.x - frame.minX, y: containerPoint.y - frame.minY)
        if let row = (fragment as? MarkdownLayoutFragment)?.tableRow, structure.contexts.indices.contains(lineIndex) {
            guard row.layout.rowHeights.indices.contains(row.row), local.y >= row.top,
                local.y < row.top + row.layout.rowHeights[row.row], containerPoint.x < row.layout.tableWidth
            else { return nil }
            let column = row.layout.column(at: containerPoint.x)
            let lineLength = structure.contentRange(ofLine: lineIndex).length
            let offset = row.cellRanges.indices.contains(column) ? NSMaxRange(row.cellRanges[column]) : lineLength
            return .tableCell(location: structure.lineStarts[lineIndex] + min(offset, lineLength))
        }
        guard structure.contexts.indices.contains(lineIndex), structure.contexts[lineIndex].allowsInlineMarkup else { return nil }
        guard let line = fragment.textLineFragments.first(where: { $0.typographicBounds.minY <= local.y && local.y < $0.typographicBounds.maxY })
        else { return nil }
        let x = local.x - line.typographicBounds.minX
        let units = lineUnits(lineIndex)
        let scanned = MarkdownLineScanner.scan(units: units, start: 0, end: units.count, context: .text)
        let selection = localSelection(forLine: lineIndex)
        func covers(_ range: NSRange) -> Bool {
            let overlap = NSIntersectionRange(range, line.characterRange)
            guard overlap.length > 0 else { return false }
            let startX = line.locationForCharacter(at: overlap.location).x
            let endX = line.locationForCharacter(at: NSMaxRange(overlap)).x
            return x >= startX - 1 && x <= max(endX, startX + 4) + 1
        }
        if case .listItem(let item) = scanned.block, let checkbox = item.checkboxRange {
            let markerRevealed = selection.map { $0.location <= item.contentStart } ?? false
            if !markerRevealed, covers(NSRange(location: checkbox.location, length: 1)) {
                return .checkbox(lineLocation: structure.lineStarts[lineIndex])
            }
        }
        for span in scanned.spans {
            if let image = span.image {
                if image.isRemote, covers(span.range) { return .link(destination: image.source) }
                continue
            }
            guard covers(span.contentRange) else { continue }
            switch span.kind {
            case .wikilink(let target, _):
                return .wikilink(target: target, isRendered: selection == nil)
            case .link(let destination):
                return .link(destination: destination)
            default:
                continue
            }
        }
        return nil
    }

    func mouseAction(at point: CGPoint, event: NSEvent) -> MarkdownMouseAction? {
        guard event.clickCount == 1 else { return nil }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !modifiers.contains(.shift), !modifiers.contains(.option), let hit = hit(at: point) else { return nil }
        let command = modifiers.contains(.command)
        switch hit {
        case .checkbox(let lineLocation):
            return .immediate { [weak self] in
                guard let self, let storage = self.textView.textStorage,
                    let edit = MarkdownEditing.toggleTask(
                        in: storage.string as NSString,
                        lineLocation: lineLocation,
                        selection: self.textView.selectedRange()
                    )
                else { return }
                self.apply(edit)
            }
        case .wikilink(let target, let isRendered):
            guard isRendered || command, !target.isEmpty else { return nil }
            return .onClick { [weak self] in
                self?.onOpenLink?(target)
            }
        case .link(let destination):
            guard command, let url = URL(string: destination), url.scheme != nil else { return nil }
            return .onClick {
                NSWorkspace.shared.open(url)
            }
        case .tableCell(let location):
            return .immediate { [weak self] in
                guard let self, let length = self.textView.textStorage?.length else { return }
                self.textView.window?.makeFirstResponder(self.textView)
                self.textView.setSelectedRange(NSRange(location: min(location, length), length: 0))
            }
        }
    }

    func showsPointingHand(at point: CGPoint, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let hit = hit(at: point) else { return false }
        let command = modifiers.contains(.command)
        switch hit {
        case .checkbox:
            return true
        case .wikilink(_, let isRendered):
            return isRendered || command
        case .link:
            return command
        case .tableCell:
            return false
        }
    }

    func closeCompletion() {
        suggestionTask?.cancel()
        suggestionTask = nil
        completion.close()
    }

    private func currentQuery() -> WikilinkQuery? {
        guard let storage = textView.textStorage else { return nil }
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return nil }
        let lineIndex = structure.lineIndex(containing: selection.location)
        guard structure.contexts.indices.contains(lineIndex) else { return nil }
        return WikilinkCompletion.query(in: storage.string as NSString, caret: selection.location, context: structure.contexts[lineIndex])
    }

    private func anchorScreenRect(for anchor: Int) -> CGRect? {
        guard let length = textView.textStorage?.length, anchor + 2 <= length else { return nil }
        let rect = textView.firstRect(forCharacterRange: NSRange(location: anchor, length: 2), actualRange: nil)
        return rect.isNull ? nil : rect
    }

    private func updateCompletion(afterTyping: Bool) {
        guard linkSuggestions != nil, let window = textView.window, window.firstResponder === textView else {
            closeCompletion()
            return
        }
        guard let query = currentQuery() else {
            dismissedAnchor = nil
            closeCompletion()
            return
        }
        if query.anchor == dismissedAnchor { return }
        if !completion.isOpen, !afterTyping { return }
        if completion.isOpen, completion.anchor != query.anchor, !afterTyping {
            closeCompletion()
            return
        }
        guard let rect = anchorScreenRect(for: query.anchor) else { return }
        completion.show(anchor: query.anchor, anchorRect: rect, parent: window)
        requestSuggestions(for: query.query)
    }

    private func requestSuggestions(for query: String) {
        guard let provider = linkSuggestions else { return }
        suggestionGeneration += 1
        let generation = suggestionGeneration
        suggestionTask?.cancel()
        suggestionTask = Task { [weak self] in
            let results = await provider(query)
            guard let self, !Task.isCancelled, generation == self.suggestionGeneration, self.completion.isOpen else { return }
            self.completion.setResults(results)
        }
    }

    private func viewportDidScroll() {
        repositionCompletion()
        if layoutIsStale {
            ensureExactLayout()
        }
        scheduleOnScreenExtentCheck()
    }

    private func scheduleOnScreenExtentCheck() {
        guard structure.lineCount > exactLayoutLineLimit, !extentCheckScheduled else { return }
        extentCheckScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.extentCheckScheduled = false
                var bottom: CGFloat = 0
                self.layoutManager.enumerateTextLayoutFragments(
                    from: self.layoutManager.documentRange.endLocation,
                    options: [.reverse, .ensuresExtraLineFragment]
                ) { fragment in
                    bottom = fragment.layoutFragmentFrame.maxY
                    return false
                }
                let drawnHeight = ceil(bottom) + self.textView.textContainerInset.height * 2
                if drawnHeight > self.textView.contentHeight + 0.5 {
                    self.textView.setContentHeight(drawnHeight)
                }
            }
        }
    }

    private func repositionCompletion() {
        guard completion.isOpen, let anchor = completion.anchor, let rect = anchorScreenRect(for: anchor) else { return }
        completion.reposition(anchorRect: rect)
    }

    private func accept(_ suggestion: LinkSuggestion) {
        let relation = completion.model.relation
        guard let query = currentQuery() else {
            closeCompletion()
            return
        }
        closeCompletion()
        apply(WikilinkCompletion.acceptance(of: suggestion.linkTarget, for: query))
        if let relation {
            onLinkRelation?(suggestion.id, relation)
        }
    }

    private func handleCompletionCommand(_ selector: Selector) -> Bool? {
        guard completion.isOpen else { return nil }
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            completion.moveSelection(by: -1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            completion.moveSelection(by: 1)
            return true
        case #selector(NSResponder.insertTab(_:)) where completion.model.offersRelations:
            completion.model.cycleRelation(by: 1)
            return true
        case #selector(NSResponder.insertBacktab(_:)) where completion.model.offersRelations:
            completion.model.cycleRelation(by: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            if let suggestion = completion.selectedSuggestion {
                accept(suggestion)
                return true
            }
            closeCompletion()
            return nil
        case #selector(NSResponder.cancelOperation(_:)):
            dismissedAnchor = completion.anchor
            closeCompletion()
            return true
        default:
            return nil
        }
    }
}

extension MarkdownEditorController: NSTextViewDelegate {
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        isEditingText = true
        scheduleDeferredWork()
        return true
    }

    func textDidChange(_ notification: Notification) {
        publishText()
        typedSinceDeferredWork = true
        scheduleDeferredWork()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if isInsideEdit || deferredWorkScheduled {
            scheduleDeferredWork()
            return
        }
        updateReveal()
        updateCompletion(afterTyping: false)
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if let handled = handleCompletionCommand(commandSelector) {
            return handled
        }
        guard let storage = textView.textStorage else { return false }
        let text = storage.string as NSString
        let selection = textView.selectedRange()
        let lineIndex = structure.lineIndex(containing: selection.location)
        let context = structure.contexts.indices.contains(lineIndex) ? structure.contexts[lineIndex] : .text
        if context.isTable {
            switch commandSelector {
            case #selector(NSResponder.insertTab(_:)):
                return performTableCommand(.nextCell)
            case #selector(NSResponder.insertBacktab(_:)):
                return performTableCommand(.previousCell)
            case #selector(NSResponder.insertNewline(_:)):
                return performTableCommand(.newRow)
            default:
                break
            }
        }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            guard let edit = MarkdownEditing.continueBlock(in: text, selection: selection, context: context) else { return false }
            apply(edit)
            return true
        case #selector(NSResponder.insertTab(_:)):
            guard context == .text, let edit = MarkdownEditing.indentLists(in: text, selection: selection, outdent: false) else {
                return false
            }
            apply(edit)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            guard context == .text, let edit = MarkdownEditing.indentLists(in: text, selection: selection, outdent: true) else {
                return false
            }
            apply(edit)
            return true
        default:
            return false
        }
    }
}

extension MarkdownEditorController: NSTextStorageDelegate {
    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        updateMirror(storage: textStorage, editedRange: editedRange, changeInLength: delta)
        if let dirty = dirtyLayoutRange, delta != 0, dirty.location > editedRange.location {
            dirtyLayoutRange = NSRange(location: max(0, dirty.location + delta), length: dirty.length)
        }
        markLayoutDirty(editedRange)
        let previousLineCount = structure.lineCount
        let changed = structure.update(units: storageUnits(), editedRange: editedRange, changeInLength: delta)
        var lines = IndexSet(changed)
        let edited = structure.lineIndices(intersecting: editedRange)
        if structure.lineCount != previousLineCount {
            pendingLineDelta += structure.lineCount - previousLineCount
            let lower = max(0, edited.lowerBound - 1)
            let upper = min(structure.lineCount - 1, edited.upperBound + 1)
            lines.insert(integersIn: lower...upper)
        }
        for line in edited {
            if let block = structure.blockLines(around: line) {
                lines.insert(integersIn: block)
            }
        }
        if edited.lowerBound > 0, let block = structure.tableBlockLines(around: edited.lowerBound - 1) {
            lines.insert(integersIn: block)
        }
        if edited.upperBound + 1 < structure.lineCount, let block = structure.tableBlockLines(around: edited.upperBound + 1) {
            lines.insert(integersIn: block)
        }
        lines.subtract(IndexSet(integersIn: edited.lowerBound...edited.upperBound))
        pendingLines.formUnion(lines)
        scheduleDeferredWork()
    }
}

extension MarkdownEditorController: NSTextContentStorageDelegate {
    func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        paragraph(for: range)
    }
}

extension MarkdownEditorController: NSTextLayoutManagerDelegate {
    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        MarkdownLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

