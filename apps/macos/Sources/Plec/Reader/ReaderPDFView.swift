import AppKit
import PDFKit
import SwiftUI

final class ReaderPDFView: PDFView {
    var keyHandler: ((NSEvent) -> Bool)?
    var highlightClickHandler: ((PDFAnnotation, PDFPage, CGPoint) -> Void)?
    var contextItemsProvider: ((PDFAnnotation?, PDFPage?) -> [NSMenuItem])?
    var becameKeyHandler: (() -> Void)?
    var pageChangeHandler: (() -> Void)?
    var selectionChangeHandler: (() -> Void)?
    var scaleChangeHandler: (() -> Void)?
    var takesFocusWhenShown = true
    var handlesKeysOnlyWhenFocused = false
    private(set) var pendingPageIndex: Int?

    private var keyMonitor: Any?
    private var windowObserver: NSObjectProtocol?
    private var viewObservers: [NSObjectProtocol] = []
    private var pressedHighlight: (annotation: PDFAnnotation, page: PDFPage, point: CGPoint)?
    private var pressLocation: CGPoint = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        displayMode = .singlePageContinuous
        displayDirection = .vertical
        displaysPageBreaks = true
        pageBreakMargins = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        autoScales = true
        backgroundColor = .underPageBackgroundColor
        interpolationQuality = .high
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    func teardown() {
        removeWindowHooks()
        keyHandler = nil
        highlightClickHandler = nil
        contextItemsProvider = nil
        becameKeyHandler = nil
        pageChangeHandler = nil
        selectionChangeHandler = nil
        scaleChangeHandler = nil
    }

    private var pageAttempts = 0

    func display(_ newDocument: PDFDocument, startingAt pageIndex: Int) {
        pendingPageIndex = pageIndex
        pageAttempts = 0
        document = newDocument
        autoScales = true
        applyPendingPageIfPossible()
    }

    override func layout() {
        super.layout()
        if pendingPageIndex != nil {
            Task { @MainActor [weak self] in
                self?.applyPendingPageIfPossible()
            }
        }
    }

    private func applyPendingPageIfPossible() {
        guard let index = pendingPageIndex, window != nil, bounds.height > 0, let document else {
            return
        }
        if index > 0, let page = document.page(at: index) {
            go(to: page)
            if currentPage !== page, pageAttempts < 12 {
                pageAttempts += 1
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(40))
                    self?.applyPendingPageIfPossible()
                }
                return
            }
        }
        pendingPageIndex = nil
        pageChangeHandler?()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        removeWindowHooks()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            return
        }
        let center = NotificationCenter.default
        viewObservers = [
            center.addObserver(forName: .PDFViewPageChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pageChangeHandler?()
                }
            },
            center.addObserver(forName: .PDFViewSelectionChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.selectionChangeHandler?()
                }
            },
            center.addObserver(forName: .PDFViewScaleChanged, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scaleChangeHandler?()
                }
            },
        ]
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window,
                    !self.handlesKeysOnlyWhenFocused || self.holdsKeyboardFocus
                else {
                    return false
                }
                return self.keyHandler?(event) == true
            }
            return handled ? nil : event
        }
        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.becameKeyHandler?()
            }
        }
        Task { @MainActor [weak self] in
            guard let self, let window = self.window else {
                return
            }
            if self.takesFocusWhenShown {
                window.makeFirstResponder(self)
            }
            self.applyPendingPageIfPossible()
        }
    }

    var holdsKeyboardFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else {
            return false
        }
        return responder === self || responder.isDescendant(of: self)
    }

    private func removeWindowHooks() {
        viewObservers.forEach(NotificationCenter.default.removeObserver)
        viewObservers = []
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
        }
        windowObserver = nil
    }

    private func highlight(at event: NSEvent) -> (annotation: PDFAnnotation, page: PDFPage, point: CGPoint)? {
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: false) else {
            return nil
        }
        let pagePoint = convert(point, to: page)
        guard let annotation = PDFHighlights.highlight(at: pagePoint, on: page) else {
            return nil
        }
        return (annotation, page, point)
    }

    override func mouseDown(with event: NSEvent) {
        pressedHighlight = event.clickCount == 1 && event.modifierFlags.intersection([.shift, .command]).isEmpty
            ? highlight(at: event) : nil
        pressLocation = event.locationInWindow
        super.mouseDown(with: event)
        if pressedHighlight != nil, NSEvent.pressedMouseButtons & 1 == 0 {
            finishPress(at: window?.mouseLocationOutsideOfEventStream ?? pressLocation)
        }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishPress(at: event.locationInWindow)
    }

    private func finishPress(at location: CGPoint) {
        guard let pressed = pressedHighlight else {
            return
        }
        pressedHighlight = nil
        let moved = hypot(location.x - pressLocation.x, location.y - pressLocation.y)
        let selected = currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard moved < 4, selected.isEmpty else {
            return
        }
        highlightClickHandler?(pressed.annotation, pressed.page, pressed.point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let base = super.menu(for: event)
        let hit = highlight(at: event)
        let point = convert(event.locationInWindow, from: nil)
        let items = contextItemsProvider?(hit?.annotation, hit?.page ?? page(for: point, nearest: true)) ?? []
        guard !items.isEmpty else {
            return base
        }
        let menu = base ?? NSMenu()
        if !menu.items.isEmpty {
            menu.insertItem(.separator(), at: 0)
        }
        for item in items.reversed() {
            menu.insertItem(item, at: 0)
        }
        return menu
    }
}

nonisolated final class ReaderMenuItem: NSMenuItem {
    private var handler: (@MainActor () -> Void)?

    @MainActor
    convenience init(
        _ title: String,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        image: NSImage? = nil,
        state: NSControl.StateValue = .off,
        handler: @escaping @MainActor () -> Void
    ) {
        self.init(title: title, action: #selector(fire), keyEquivalent: key)
        self.handler = handler
        target = self
        keyEquivalentModifierMask = modifiers
        self.image = image
        self.state = state
    }

    @MainActor @objc private func fire() {
        handler?()
    }
}

struct ReaderPDFRepresentable: NSViewRepresentable {
    let pdfView: ReaderPDFView

    func makeNSView(context: Context) -> ReaderPDFView {
        pdfView
    }

    func updateNSView(_ nsView: ReaderPDFView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReaderPDFView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 480, height: proposal.height ?? 480)
    }
}

struct ReaderThumbnailsRepresentable: NSViewRepresentable {
    let pdfView: ReaderPDFView

    func makeNSView(context: Context) -> PDFThumbnailView {
        let view = PDFThumbnailView()
        view.pdfView = pdfView
        view.thumbnailSize = CGSize(width: 118, height: 152)
        view.maximumNumberOfColumns = 1
        view.backgroundColor = .clear
        view.allowsDragging = false
        view.allowsMultipleSelection = false
        return view
    }

    func updateNSView(_ nsView: PDFThumbnailView, context: Context) {
        if nsView.pdfView !== pdfView {
            nsView.pdfView = pdfView
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PDFThumbnailView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: proposal.height ?? 400)
    }
}
