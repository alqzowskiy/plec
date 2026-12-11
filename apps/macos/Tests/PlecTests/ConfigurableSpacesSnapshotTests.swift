import AppKit
import Foundation
import PlecCore
import SwiftUI
import Testing

@testable import Plec

@MainActor
@Suite(.serialized)
struct ConfigurableSpacesSnapshotTests {
    private static let appearances: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    private func render(
        _ content: some View,
        size: CGSize,
        appearance: NSAppearance.Name,
        named name: String
    ) async throws -> NSBitmapImageRep {
        try #require(
            await HiddenRender.image(
                of: content,
                size: size,
                appearance: appearance,
                named: "spaces-\(name)",
                settle: .milliseconds(900)
            )
        )
    }

    private func sidebar(_ model: AppModel) -> some View {
        SidebarView()
            .environment(model)
            .environment(\.typeCatalog, model.typeCatalog)
    }

    @Test
    func aProjectSidebarDrawsItsOwnTabs() async throws {
        let project = try await PresetSpace.make(.project)
        let research = try await PresetSpace.make(.research)
        defer {
            project.remove()
            research.remove()
        }
        _ = try await project.create(.task, "Ship the release")
        _ = try await project.create(.decision, "Keep plain files")
        let size = CGSize(width: 260, height: 560)
        for (suffix, appearance) in Self.appearances {
            let drawn = try await render(sidebar(project.model), size: size, appearance: appearance, named: "sidebar-project-\(suffix)")
            #expect(OffscreenSnapshot.distinctColors(in: drawn) > 8)
            let other = try await render(sidebar(research.model), size: size, appearance: appearance, named: "sidebar-research-\(suffix)")
            #expect(HiddenRender.differingPixels(drawn, other) > 300)
        }
        try await project.model.setTab(.task, hidden: true)
        let fewer = try await render(sidebar(project.model), size: size, appearance: .darkAqua, named: "sidebar-project-hidden-dark")
        let all = try await render(sidebar(research.model), size: size, appearance: .darkAqua, named: "sidebar-research-again-dark")
        #expect(HiddenRender.differingPixels(fewer, all) > 300)
    }

    @Test
    func theTabsPaneListsTabsAndFields() async throws {
        let space = try await PresetSpace.make(.project)
        defer {
            space.remove()
        }
        let model = space.model
        try await model.addField(to: .overview, label: "Due", kind: .date, choices: [])
        let size = CGSize(width: 560, height: TabsSettingsView.paneHeight + 16)
        let pane = TabsSettingsView()
            .environment(model)
            .environment(\.typeCatalog, model.typeCatalog)
        var healthy: [NSBitmapImageRep] = []
        for (suffix, appearance) in Self.appearances {
            let drawn = try await render(pane, size: size, appearance: appearance, named: "tabs-pane-\(suffix)")
            #expect(OffscreenSnapshot.distinctColors(in: drawn) > 12)
            healthy.append(drawn)
        }
        try "version: 1\ntypes: [\n".write(to: space.spaceFile, atomically: true, encoding: .utf8)
        await model.reloadSpace()
        #expect(!model.canEditSpace)
        let broken = try await render(pane, size: size, appearance: .darkAqua, named: "tabs-pane-broken-dark")
        #expect(HiddenRender.differingPixels(broken, healthy[1]) > 1000)
    }

    @Test
    func thePresetChooserPreviewsEachPreset() async throws {
        let space = try await PresetSpace.make(.blank)
        defer {
            space.remove()
        }
        let size = CGSize(width: 520, height: 520)
        var drawn: [SpacePreset: NSBitmapImageRep] = [:]
        for preset in SpacePresetText.all {
            let sheet = NewSpaceSheet(preset: preset).environment(space.model)
            for (suffix, appearance) in Self.appearances {
                let image = try await render(
                    sheet,
                    size: size,
                    appearance: appearance,
                    named: "preset-\(SpacePresetText.title(preset).lowercased())-\(suffix)"
                )
                #expect(OffscreenSnapshot.distinctColors(in: image) > 10)
                if suffix == "dark" {
                    drawn[preset] = image
                }
            }
        }
        let research = try #require(drawn[.research])
        let project = try #require(drawn[.project])
        let blank = try #require(drawn[.blank])
        #expect(HiddenRender.differingPixels(research, project) > 500)
        #expect(HiddenRender.differingPixels(project, blank) > 500)
    }

    @Test
    func aCustomCardShowsEveryKindOfField() async throws {
        let space = try await PresetSpace.make(.blank)
        defer {
            space.remove()
        }
        let model = space.model
        let kinds: [(String, FieldKind)] = [
            ("Summary", .text), ("Details", .longText), ("Estimate", .integer), ("Budget", .number),
            ("People", .list), ("Mood", .choice), ("Due date", .date), ("Done", .checkbox), ("Website", .url),
        ]
        for (label, kind) in kinds {
            try await model.addField(to: .note, label: label, kind: kind, choices: kind == .choice ? ["calm", "busy"] : [])
        }
        let name = { (label: String) in model.fields(for: .note).first { $0.label == label }?.name ?? label }
        let filled = try await space.create(
            .note,
            "Plan the trip",
            fields: [
                Field(name: name("Summary"), value: .text(value: "Two days by the sea")),
                Field(name: name("Details"), value: .text(value: "Train there, walk back")),
                Field(name: name("Estimate"), value: .integer(value: 3)),
                Field(name: name("Budget"), value: .number(value: 120.5)),
                Field(name: name("People"), value: .list(values: ["Ada", "Grace"])),
                Field(name: name("Mood"), value: .text(value: "busy")),
                Field(name: name("Due date"), value: .date(value: "2026-12-24")),
                Field(name: name("Done"), value: .bool(value: true)),
                Field(name: name("Website"), value: .text(value: "https://example.org/trip")),
            ]
        )
        let empty = try await space.create(.note, "Plan the trip")
        let client = try space.client()
        let size = CGSize(width: 760, height: 620)
        for (suffix, appearance) in Self.appearances {
            let card = ObjectDetailView(objectID: filled.id, client: client)
                .environment(model)
                .environment(\.typeCatalog, model.typeCatalog)
            let drawn = try await render(card, size: size, appearance: appearance, named: "custom-card-\(suffix)")
            #expect(OffscreenSnapshot.distinctColors(in: drawn) > 12)
            let bare = ObjectDetailView(objectID: empty.id, client: client)
                .environment(model)
                .environment(\.typeCatalog, model.typeCatalog)
            let plain = try await render(bare, size: size, appearance: appearance, named: "custom-card-empty-\(suffix)")
            #expect(HiddenRender.differingPixels(drawn, plain) > 1500)
        }
    }

    @Test
    func theProblemBannerShowsOnlyWhenTheFileIsBroken() async throws {
        let space = try await PresetSpace.make(.project)
        defer {
            space.remove()
        }
        let model = space.model
        let size = CGSize(width: 360, height: 200)
        let calm = try await render(
            SpaceProblemBanner().environment(model),
            size: size,
            appearance: .darkAqua,
            named: "problem-none-dark"
        )
        #expect(OffscreenSnapshot.distinctColors(in: calm) <= 2)
        try "version: 1\ntypes:\n  - id: Bad Id\n".write(to: space.spaceFile, atomically: true, encoding: .utf8)
        await model.reloadSpace()
        #expect(!model.spaceProblems.isEmpty)
        for (suffix, appearance) in Self.appearances {
            let shown = try await render(
                SpaceProblemBanner().environment(model),
                size: size,
                appearance: appearance,
                named: "problem-banner-\(suffix)"
            )
            #expect(OffscreenSnapshot.distinctColors(in: shown) > 6)
        }
    }
}
