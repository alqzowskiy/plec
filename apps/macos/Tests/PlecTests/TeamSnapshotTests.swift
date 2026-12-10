import AppKit
import Foundation
import PlecCore
import SwiftUI
import Testing

@testable import Plec

@MainActor
enum OffscreenSnapshot {
    static var folder: URL {
        SnapshotStore.folder.appending(path: "team", directoryHint: .isDirectory)
    }

    static func render(_ content: some View, size: CGSize) -> NSBitmapImageRep? {
        let root = content
            .frame(width: size.width, height: size.height)
            .background(Palette.sunken)
            .environment(\.colorScheme, .dark)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(
            contentRect: CGRect(x: -30000, y: -30000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        TestWindowConcealer.conceal(window)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        hosting.frame = CGRect(origin: .zero, size: size)
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        defer {
            window.contentView = nil
            window.close()
        }
        #expect(!window.isVisible)
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            return nil
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap
    }

    @discardableResult
    static func write(_ content: some View, size: CGSize, named name: String) -> NSBitmapImageRep? {
        guard let bitmap = render(content, size: size),
            let data = bitmap.representation(using: .png, properties: [:])
        else {
            return nil
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: "\(name).png"))
        return bitmap
    }

    static func distinctColors(in bitmap: NSBitmapImageRep) -> Int {
        var seen: Set<UInt32> = []
        let stepX = max(bitmap.pixelsWide / 60, 1)
        let stepY = max(bitmap.pixelsHigh / 60, 1)
        for x in stride(from: 0, to: bitmap.pixelsWide, by: stepX) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: stepY) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    continue
                }
                let packed =
                    UInt32(color.redComponent * 255) << 16 | UInt32(color.greenComponent * 255) << 8
                    | UInt32(color.blueComponent * 255)
                seen.insert(packed)
            }
        }
        return seen.count
    }
}

@Suite(.serialized)
struct TeamSnapshotTests {
    private func account() -> AccountModel {
        AccountModel(
            service: FakeSyncAccount(),
            store: MemoryTokenStore(),
            opener: { _ in },
            makeState: { "state-1" }
        )
    }

    @Test
    func accountSettingsRenderSignedOutAndSignedIn() async throws {
        let signedOut = account()
        let outImage = try #require(
            OffscreenSnapshot.write(
                AccountSettingsForm(account: signedOut, teams: TeamsModel(account: signedOut)),
                size: CGSize(width: 560, height: 250),
                named: "settings-account-signed-out"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: outImage) > 8)

        let signedIn = account()
        signedIn.signIn()
        await signedIn.handle(url: URL(string: "plec://auth?code=good-code&state=state-1")!)
        #expect(signedIn.isSignedIn)
        let inImage = try #require(
            OffscreenSnapshot.write(
                AccountSettingsForm(account: signedIn, teams: TeamsModel(account: signedIn)),
                size: CGSize(width: 560, height: 330),
                named: "settings-account-signed-in"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: inImage) > 8)
    }

    @Test
    func accountSettingsRenderTeamsPeopleAndInvitations() async throws {
        let service = FakeSyncAccount()
        let signedIn = AccountModel(service: service, store: MemoryTokenStore(), opener: { _ in }, makeState: { "state-1" })
        signedIn.signIn()
        await signedIn.handle(url: URL(string: "plec://auth?code=good-code&state=state-1")!)
        service.setInvitations([
            InvitationRecord(
                id: "orginv_1",
                teamId: "org_reading",
                teamName: "Reading Group",
                email: TeamFixtures.ada.email,
                role: "org:member",
                inviterName: "Bob Babbage",
                createdAt: 1
            )
        ])
        service.setRoster(
            [
                MemberRecord(userId: TeamFixtures.ada.id, name: TeamFixtures.ada.name, email: TeamFixtures.ada.email, imageUrl: nil, role: "org:admin"),
                MemberRecord(userId: "user_eve", name: "Eve Noether", email: "eve@example.com", imageUrl: nil, role: "org:member"),
            ],
            of: TeamFixtures.lab.id
        )
        service.setSent(
            [TeamInvitationRecord(id: "orginv_2", email: "cy@example.com", role: "org:member", createdAt: 1)],
            of: TeamFixtures.lab.id
        )
        let teams = TeamsModel(account: signedIn)
        await teams.refresh()
        let image = try #require(
            OffscreenSnapshot.write(
                AccountSettingsForm(account: signedIn, teams: teams),
                size: CGSize(width: 560, height: 640),
                named: "settings-account-teams"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: image) > 8)
        let invite = try #require(
            OffscreenSnapshot.write(
                InvitePeopleForm(
                    teamName: "Analytical Lab",
                    addresses: .constant("cy@example.com, dee@example.com"),
                    role: .constant(TeamRoles.member),
                    isWorking: false,
                    problem: nil,
                    onCancel: {},
                    onSend: {}
                ),
                size: CGSize(width: 440, height: 300),
                named: "invite-people-sheet"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: invite) > 8)
        OffscreenSnapshot.write(
            InvitationsPanelContent(
                invitations: teams.invitations,
                isWorking: { _ in false },
                onAccept: { _ in },
                onDecline: { _ in }
            )
            .padding(16),
            size: CGSize(width: 320, height: 120),
            named: "home-invitations"
        )
    }

    @Test
    func viewersRenderInRowsAndHeaders() throws {
        let viewers = [
            ObjectViewer(id: "user_bob", name: "Bob Babbage", colorHex: MemberColor.hex(for: "user_bob"), isEditing: true),
            ObjectViewer(id: "user_eve", name: "Eve Noether", colorHex: MemberColor.hex(for: "user_eve"), isEditing: false),
        ]
        let image = try #require(
            OffscreenSnapshot.write(
                VStack(alignment: .leading, spacing: 14) {
                    ViewersLine(viewers: viewers)
                    SidebarRow(title: "Literature map", symbol: "rectangle.3.group", viewers: viewers, isSelected: false) {}
                        .frame(width: 220)
                }
                .padding(16),
                size: CGSize(width: 420, height: 110),
                named: "viewers-line"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: image) > 8)
    }

    @Test
    func shareSheetRendersTheTeamPickerAndProgress() throws {
        let teams = [TeamFixtures.lab, TeamFixtures.reading]
        let picking = try #require(
            OffscreenSnapshot.write(
                ShareSpaceForm(
                    spaceName: "Thesis",
                    teams: teams,
                    activity: .idle,
                    choice: .constant(.existing(TeamFixtures.lab.id)),
                    newTeamName: .constant(""),
                    addresses: .constant(""),
                    onCancel: {},
                    onShare: {}
                ),
                size: CGSize(width: 460, height: 470),
                named: "share-sheet-team-picker"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: picking) > 8)
        let sending = try #require(
            OffscreenSnapshot.write(
                ShareSpaceForm(
                    spaceName: "Thesis",
                    teams: teams,
                    activity: .working(TransferProgress(phase: .sendingDocuments, completed: 84, total: 132)),
                    choice: .constant(.existing(TeamFixtures.lab.id)),
                    newTeamName: .constant(""),
                    addresses: .constant(""),
                    onCancel: {},
                    onShare: {}
                ),
                size: CGSize(width: 460, height: 360),
                named: "share-sheet-progress"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: sending) > 8)
        let cancelling = try #require(
            OffscreenSnapshot.write(
                ShareSpaceForm(
                    spaceName: "Thesis",
                    teams: teams,
                    activity: .cancelling,
                    choice: .constant(.existing(TeamFixtures.lab.id)),
                    newTeamName: .constant(""),
                    addresses: .constant(""),
                    onCancel: {},
                    onShare: {}
                ),
                size: CGSize(width: 460, height: 360),
                named: "share-sheet-cancelling"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: cancelling) > 8)
        OffscreenSnapshot.write(
            ShareSpaceForm(
                spaceName: "Thesis",
                teams: [],
                activity: .failed("cy@example.com is already in this team"),
                choice: .constant(.newTeam),
                newTeamName: .constant("Thesis"),
                addresses: .constant("bob@example.com, cy@example.com"),
                onCancel: {},
                onShare: {}
            ),
            size: CGSize(width: 460, height: 470),
            named: "share-sheet-no-team"
        )
    }

    @Test
    func joinFlowRendersTheFolderAndProgress() throws {
        let choosing = try #require(
            OffscreenSnapshot.write(
                JoinSpaceForm(
                    space: TeamFixtures.reader,
                    folder: "/Users/researcher/Documents/Plec Spaces/Reader",
                    activity: .idle,
                    onChooseFolder: {},
                    onCancel: {},
                    onOpen: {}
                ),
                size: CGSize(width: 460, height: 270),
                named: "join-flow-folder"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: choosing) > 8)
        let receiving = try #require(
            OffscreenSnapshot.write(
                JoinSpaceForm(
                    space: TeamFixtures.reader,
                    folder: "/Users/researcher/Documents/Plec Spaces/Reader",
                    activity: .working(TransferProgress(phase: .receivingDocuments, completed: 41, total: 96)),
                    onChooseFolder: {},
                    onCancel: {},
                    onOpen: {}
                ),
                size: CGSize(width: 460, height: 320),
                named: "join-flow-progress"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: receiving) > 8)
    }

    private var teamAvatars: [PresenceAvatar] {
        [
            PresenceAvatar(id: "user_bob", name: "Bob Babbage", colorHex: MemberColor.hex(for: "user_bob"), isOnline: true),
            PresenceAvatar(id: "user_eve", name: "Eve Noether", colorHex: MemberColor.hex(for: "user_eve"), isOnline: true),
            PresenceAvatar(id: "user_cy", name: "Cy Hopper", colorHex: MemberColor.hex(for: "user_cy"), isOnline: false),
            PresenceAvatar(id: "user_dan", name: "Dan Turing", colorHex: MemberColor.hex(for: "user_dan"), isOnline: false),
            PresenceAvatar(id: "user_fay", name: "Fay Shannon", colorHex: MemberColor.hex(for: "user_fay"), isOnline: false),
        ]
    }

    private func header(status: SyncDisplayStatus, avatars: [PresenceAvatar], overflow: Int) -> some View {
        HStack(spacing: 14) {
            Text(verbatim: "Thesis")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Palette.textPrimary)
            PresenceBarContent(
                avatars: avatars,
                overflow: overflow,
                status: status,
                problems: [],
                onInvite: {},
                onSignIn: {}
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
    }

    @Test
    func presenceBarRendersAvatarsAndTheStatusDot() throws {
        let synced = try #require(
            OffscreenSnapshot.write(
                header(status: .synced, avatars: teamAvatars, overflow: 2),
                size: CGSize(width: 620, height: 80),
                named: "presence-bar-synced"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: synced) > 8)
        OffscreenSnapshot.write(
            header(status: .syncing(3), avatars: Array(teamAvatars.prefix(2)), overflow: 0),
            size: CGSize(width: 620, height: 80),
            named: "presence-bar-syncing"
        )
        OffscreenSnapshot.write(
            header(status: .offline, avatars: [], overflow: 0),
            size: CGSize(width: 620, height: 80),
            named: "presence-bar-offline"
        )
    }

    @Test
    func statusPopoverRendersEveryState() throws {
        let states: [(String, SyncDisplayStatus, [String])] = [
            ("synced", .synced, []),
            ("syncing", .syncing(3), []),
            ("connecting", .connecting, []),
            ("offline", .offline, []),
            ("signed-out", .signedOut, []),
            ("sign-in-again", .error(SyncDisplayStatus.signInAgainMessage), []),
            ("not-shared", .error(SyncDisplayStatus.notSharedMessage), ["Ideas/Draft.md could not be read: the front matter is not valid YAML"]),
        ]
        for (name, status, problems) in states {
            let image = try #require(
                OffscreenSnapshot.write(
                    SyncStatusDetails(status: status, problems: problems, onSignIn: {})
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(Palette.raised),
                    size: CGSize(width: 290, height: status.needsSignIn ? 168 : problems.isEmpty ? 140 : 210),
                    named: "status-popover-\(name)"
                )
            )
            #expect(OffscreenSnapshot.distinctColors(in: image) > 4)
        }
    }
}
