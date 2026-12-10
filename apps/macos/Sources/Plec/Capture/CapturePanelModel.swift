import CoreGraphics
import Observation
import PlecCore

nonisolated struct CaptureSpaceEntry: Equatable, Identifiable, Sendable {
    let space: Space
    let isChecked: Bool
    let isEnabled: Bool

    var id: String {
        space.path
    }

    static func entries(
        spaces: [Space],
        checkedPath: String?,
        keepsCheckedEnabled: Bool
    ) -> [CaptureSpaceEntry] {
        spaces.map { space in
            let checked = checkedPath.map { CaptureWriter.isSameFolder($0, space.path) } ?? false
            return CaptureSpaceEntry(
                space: space,
                isChecked: checked,
                isEnabled: space.isAvailable || (keepsCheckedEnabled && checked)
            )
        }
    }
}

nonisolated struct CaptureContext: Sendable {
    var phase: AppModel.Phase
    var spaces: [Space]
    var currentPath: String
    var client: VaultClient?
}

nonisolated struct CaptureDestination: Sendable {
    let path: String
    let client: VaultClient?
}

extension AppModel {
    var captureContext: CaptureContext {
        CaptureContext(phase: phase, spaces: spaces, currentPath: vaultPath, client: client)
    }
}

@MainActor
@Observable
final class CapturePanelModel {
    typealias Saver = @Sendable (CaptureIntent, CaptureDestination) async throws -> CaptureResult

    static let standardSaver: Saver = { intent, destination in
        if let client = destination.client {
            return try await client.perform { try CaptureWriter.save(intent, in: $0) }
        }
        let path = destination.path
        return try await Task.detached(priority: .userInitiated) {
            try CaptureWriter.save(intent, toSpaceAt: path)
        }.value
    }

    private(set) var text = ""
    private(set) var failure: String?
    private(set) var isSaving = false
    private(set) var chosenPath: String?

    @ObservationIgnored private var contentSize = CGSize.zero
    @ObservationIgnored var onSaved: (() -> Void)?
    @ObservationIgnored var onPaperImported: ((String) -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?
    @ObservationIgnored var onOpenApp: (() -> Void)?
    @ObservationIgnored var onSizeChange: ((CGSize) -> Void)?
    @ObservationIgnored var focusEditor: ((Bool) -> Void)?
    @ObservationIgnored private let context: () -> CaptureContext
    @ObservationIgnored private let saver: Saver

    init(context: @escaping () -> CaptureContext, saver: @escaping Saver = CapturePanelModel.standardSaver) {
        self.context = context
        self.saver = saver
    }

    var intent: CaptureIntent? {
        CaptureIntent.parse(text)
    }

    var needsSpace: Bool {
        let current = context()
        return current.phase == .needsSpace || !current.spaces.contains(where: \.isAvailable)
    }

    var entries: [CaptureSpaceEntry] {
        CaptureSpaceEntry.entries(
            spaces: context().spaces,
            checkedPath: target?.path,
            keepsCheckedEnabled: false
        )
    }

    var target: Space? {
        let current = context()
        let available = current.spaces.filter(\.isAvailable)
        if let chosenPath, let chosen = available.first(where: { CaptureWriter.isSameFolder($0.path, chosenPath) }) {
            return chosen
        }
        if let match = available.first(where: { CaptureWriter.isSameFolder($0.path, current.currentPath) }) {
            return match
        }
        return available.first
    }

    var statusPrefix: String {
        switch intent?.kind {
        case .idea:
            isSaving ? CaptureStrings.Panel.savingIdea : CaptureStrings.Panel.idea
        case .paper:
            switch intent?.paperSource {
            case .doi: isSaving ? CaptureStrings.Panel.askingDoi : CaptureStrings.Panel.paperDoi
            default: isSaving ? CaptureStrings.Panel.askingArxiv : CaptureStrings.Panel.paper
            }
        case nil:
            CaptureStrings.Panel.saveTo
        }
    }

    func edit(_ newText: String) {
        guard newText != text else {
            return
        }
        text = newText
        failure = nil
    }

    func choose(_ space: Space) {
        chosenPath = space.path
        failure = nil
    }

    func updateContentSize(_ size: CGSize) {
        guard size != contentSize else {
            return
        }
        contentSize = size
        onSizeChange?(size)
    }

    func prepareForPresentation() {
        if text.isEmpty {
            chosenPath = nil
            failure = nil
        }
    }

    func discard() {
        guard !isSaving else {
            return
        }
        text = ""
        failure = nil
        chosenPath = nil
    }

    func save() async {
        guard !isSaving, let intent else {
            return
        }
        guard let target else {
            failure = CaptureStrings.Errors.noSpace
            return
        }
        let current = context()
        let destination = CaptureDestination(
            path: target.path,
            client: CaptureWriter.isSameFolder(target.path, current.currentPath) ? current.client : nil
        )
        isSaving = true
        failure = nil
        do {
            let result = try await saver(intent, destination)
            if result.objectType == .paper, destination.client != nil {
                onPaperImported?(result.id)
            }
            text = ""
            chosenPath = nil
            isSaving = false
            onSaved?()
        } catch {
            isSaving = false
            failure = describe(error)
        }
    }

    func cancel() {
        discard()
        onCancel?()
    }

    func openApp() {
        onOpenApp?()
    }
}
