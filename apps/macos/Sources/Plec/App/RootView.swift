import PlecCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(UpdateModel.self) private var updates
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var hasPresentedFirstRunScreens = false

    var body: some View {
        @Bindable var model = model
        @Bindable var updates = updates
        ZStack {
            switch model.phase {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .needsSpace:
                FirstSpaceView()
            case .failed(let message):
                EmptyStateView(
                    symbol: "externaldrive.badge.exclamationmark",
                    title: String(localized: "The vault cannot be opened"),
                    message: message,
                    actionTitle: String(localized: "Open Settings…"),
                    action: { openSettings() }
                )
            case .ready:
                AtlasShell()
            }
            if model.isQuickOpenPresented {
                QuickOpenOverlay()
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .sheet(isPresented: $model.isArxivImportPresented) {
            PaperImportSheet()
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
        .sheet(isPresented: $model.isOnboardingPresented) {
            OnboardingView {
                UserDefaults.standard.set(true, forKey: UpdatePreferences.completedOnboardingKey)
                model.isOnboardingPresented = false
            }
        }
        .sheet(isPresented: $model.isNewSpacePresented) {
            NewSpaceSheet()
        }
        .sheet(isPresented: $model.isNewItemChooserPresented) {
            NewItemSheet()
        }
        .sheet(isPresented: $model.isShareSheetPresented) {
            ShareSpaceSheet()
        }
        .sheet(item: $model.joiningSpace) { space in
            JoinSpaceSheet(space: space)
        }
        .sheet(item: $model.invitingTeam) { team in
            InvitePeopleSheet(team: team, teams: model.teams)
        }
        .onOpenURL { url in
            if InvitationsLink.matches(url) {
                model.showAccountSettings()
                openSettings()
            } else {
                Task {
                    await model.account.handle(url: url)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await model.teams.refreshInvitations()
            }
            model.projectMemory.refresh()
        }
        .sheet(isPresented: $updates.isSheetPresented) {
            UpdateSheet(updates: updates)
        }
        .task {
            await model.start()
            await updates.checkAutomaticallyIfDue()
        }
        .onChange(of: model.phase, initial: true) { _, phase in
            if phase == .ready {
                presentFirstRunScreens()
            }
        }
        .environment(\.typeCatalog, model.typeCatalog)
    }
}

extension RootView {
    fileprivate func presentFirstRunScreens() {
        guard !AppEnvironment.isRunningTests, !hasPresentedFirstRunScreens else {
            return
        }
        hasPresentedFirstRunScreens = true
        let defaults = UserDefaults.standard
        let version = updates.currentVersion
        let previousVersion = defaults.string(forKey: UpdatePreferences.lastRunVersionKey)
        defaults.set(version, forKey: UpdatePreferences.lastRunVersionKey)
        if !defaults.bool(forKey: UpdatePreferences.completedOnboardingKey) {
            model.isOnboardingPresented = true
        } else if let previousVersion, isNewerVersion(candidate: version, current: previousVersion) {
            openWindow(id: WindowIdentifier.whatsNew)
        }
    }
}
