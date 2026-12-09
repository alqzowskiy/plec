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
                AccountSettingsForm(account: signedOut),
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
                AccountSettingsForm(account: signedIn),
                size: CGSize(width: 560, height: 330),
                named: "settings-account-signed-in"
            )
        )
        #expect(OffscreenSnapshot.distinctColors(in: inImage) > 8)
    }
}
