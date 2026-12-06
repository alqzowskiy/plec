import PluraCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var model = model
        ZStack {
            switch model.phase {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                EmptyStateView(
                    symbol: "externaldrive.badge.exclamationmark",
                    title: String(localized: "The vault cannot be opened"),
                    message: message,
                    actionTitle: String(localized: "Open Settings…"),
                    action: { openSettings() }
                )
            case .ready:
                MainSplitView()
            }
            if model.isQuickOpenPresented {
                QuickOpenOverlay()
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .sheet(isPresented: $model.isArxivImportPresented) {
            ArxivImportSheet()
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        model.alertMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
        .task {
            await model.start()
        }
    }
}

struct MainSplitView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .board(let path) = model.selection, let client = model.client {
            NavigationSplitView {
                SidebarView()
            } detail: {
                BoardScreen(path: path, client: client)
                    .id(path)
            }
        } else {
            NavigationSplitView {
                SidebarView()
            } content: {
                ContentColumn()
            } detail: {
                DetailColumn()
            }
        }
    }
}
