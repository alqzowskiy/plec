import SwiftUI

nonisolated struct ReaderTarget: Codable, Hashable, Sendable {
    let objectID: String
    let spacePath: String
}

nonisolated enum ReaderWindow {
    static let id = "reader"
}

struct ReaderScene: Scene {
    let model: AppModel

    var body: some Scene {
        WindowGroup(Text(ReaderStrings.Entry.windowTitle), id: ReaderWindow.id, for: ReaderTarget.self) { $target in
            ReaderWindowRoot(target: target)
                .environment(model)
        }
        .defaultSize(width: 860, height: 980)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
    }
}

struct ReaderWindowRoot: View {
    let target: ReaderTarget?
    var defaults: UserDefaults = .standard
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let target, let client = model.client, model.vaultPath == target.spacePath {
                ReaderSession(objectID: target.objectID, client: client, defaults: defaults)
                    .id(target)
            } else if model.phase == .loading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView(
                    symbol: "doc.text.magnifyingglass",
                    title: ReaderStrings.States.unavailableTitle,
                    message: ReaderStrings.States.unavailableMessage
                )
                .navigationTitle(ReaderStrings.Entry.windowTitle)
            }
        }
        .frame(minWidth: 520, minHeight: 420)
    }
}

struct ReaderSession: View {
    @State private var reader: ReaderModel
    @Environment(AppModel.self) private var model

    init(objectID: String, client: VaultClient, defaults: UserDefaults) {
        _reader = State(initialValue: ReaderModel(objectID: objectID, client: client, defaults: defaults))
    }

    var body: some View {
        ReaderView(reader: reader)
            .onChange(of: model.objectsVersion) {
                Task {
                    await reader.objectMayHaveChanged()
                }
            }
    }
}

struct ReadPaperButton: View {
    let objectID: String
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: ReaderWindow.id, value: ReaderTarget(objectID: objectID, spacePath: model.vaultPath))
        } label: {
            Label(ReaderStrings.Entry.read, systemImage: "book")
        }
        .buttonStyle(.borderedProminent)
        .help(ReaderStrings.Entry.readHelp)
    }
}
