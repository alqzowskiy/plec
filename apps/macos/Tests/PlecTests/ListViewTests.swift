import Foundation
import PlecCore
import Testing

@testable import Plec

func listSummary(
    _ id: String,
    title: String,
    type: ObjectType = .paper,
    fields: [Field] = [],
    tags: [String] = [],
    updated: String = "2026-12-01T10:00:00Z"
) -> ObjectSummary {
    ObjectSummary(
        id: id,
        objectType: type,
        title: title,
        path: "Papers/\(title).md",
        revision: "revision-\(id)",
        created: updated,
        updated: updated,
        fields: fields,
        tags: tags,
        preview: ""
    )
}

@MainActor
@Suite
struct ListViewMemoryTests {
    private func model() -> AppModel {
        AppModel(listViews: ListViewMemory(defaults: nil))
    }

    @Test
    func everyTabStartsAsAList() {
        let model = model()
        for type in ObjectType.displayOrder {
            #expect(model.defaultListView(for: type) == .list)
            #expect(model.listViewMode(for: type) == .list)
        }
        #expect(model.wideListMode == nil)
    }

    @Test
    func theChoiceIsRememberedPerSpaceAndType() {
        let memory = ListViewMemory(defaults: nil)
        memory.update(inSpace: "/spaces/one", type: .paper) { $0.mode = .table }
        memory.update(inSpace: "/spaces/one", type: .idea) { $0.mode = .kanban }
        memory.update(inSpace: "/spaces/two", type: .paper) { $0.mode = .kanban }

        #expect(memory.settings(inSpace: "/spaces/one", type: .paper).mode == .table)
        #expect(memory.settings(inSpace: "/spaces/one", type: .idea).mode == .kanban)
        #expect(memory.settings(inSpace: "/spaces/two", type: .paper).mode == .kanban)
        #expect(memory.settings(inSpace: "/spaces/two", type: .idea).mode == nil)
        #expect(memory.settings(inSpace: "/spaces/one", type: .concept) == ListViewSettings())
    }

    @Test
    func settingsSurviveARestartThroughUserDefaults() throws {
        let suite = "plec.tests.list-views.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
        }
        let first = ListViewMemory(defaults: defaults)
        first.update(inSpace: "/spaces/one", type: .paper) { settings in
            settings.mode = .table
            settings.hiddenColumns = ["field.doi", "field.arxiv_id"]
            settings.sort = TableSort(column: "field.year", ascending: false)
            settings.groupBy = "status"
        }

        let second = ListViewMemory(defaults: defaults)
        let restored = second.settings(inSpace: "/spaces/one", type: .paper)
        #expect(restored.mode == .table)
        #expect(restored.hiddenColumns == ["field.doi", "field.arxiv_id"])
        #expect(restored.sort == TableSort(column: "field.year", ascending: false))
        #expect(restored.groupBy == "status")
        #expect(second.settings(inSpace: "/spaces/two", type: .paper) == ListViewSettings())
    }

    @Test
    func kanbanIsOfferedOnlyForTypesWithAChoiceField() {
        let model = model()
        #expect(model.canShow(.kanban, for: .paper))
        #expect(model.canShow(.kanban, for: .idea))
        #expect(!model.canShow(.kanban, for: .concept))
        #expect(!model.canShow(.kanban, for: .direction))
        #expect(model.canShow(.table, for: .concept))

        model.showList(as: .kanban, for: .concept)
        #expect(model.listViewMode(for: .concept) == .list)

        model.listViews.update(inSpace: model.vaultPath, type: .direction) { $0.mode = .kanban }
        #expect(model.listViewMode(for: .direction) == .list)
    }

    @Test
    func onlyTypeListsUseTheWideViews() {
        let model = model()
        model.showList(as: .table, for: .paper)
        model.showList(as: .kanban, for: .idea)

        model.selection = .objects(.paper)
        #expect(model.wideListMode == .table)
        model.selection = .objects(.idea)
        #expect(model.wideListMode == .kanban)
        model.selection = .objects(.concept)
        #expect(model.wideListMode == nil)
        model.selection = .tag("diversity")
        #expect(model.wideListMode == nil)
        model.selection = .trash
        #expect(model.wideListMode == nil)
    }

    @Test
    func theGroupingFieldIsTheFirstChoiceFieldUntilAnotherIsPicked() throws {
        let model = model()
        #expect(model.groupingField(for: .paper)?.name == "stance")
        #expect(model.groupingField(for: .idea)?.name == "status")
        #expect(model.groupingField(for: .concept) == nil)
        #expect(model.groupingField(for: .direction) == nil)
        #expect(model.groupableFields(for: .idea).map(\.name) == ["status", "pipeline_stage"])

        let status = try #require(model.fields(for: .paper).first { $0.name == "status" })
        model.group(.paper, by: status)
        #expect(model.kanbanField(for: .paper)?.name == "status")
        #expect(model.kanbanField(for: .idea)?.name == "status")

        model.listViews.update(inSpace: model.vaultPath, type: .idea) { $0.groupBy = "directions" }
        #expect(model.kanbanField(for: .idea)?.name == "status")
    }

    @Test
    func fieldsCarryTheirLocalizedLabels() throws {
        let model = model()
        let url = try #require(model.fields(for: .paper).first { $0.name == "url" })
        #expect(url.label == DisplayText.fieldName("url"))
        let stance = try #require(model.fields(for: .paper).first { $0.name == "stance" })
        #expect(stance.label(forChoice: "supports") == DisplayText.choice("supports"))
        #expect(stance.label(forChoice: "something else") == "something else")
        #expect(model.fields(for: .paper).first { $0.name == "pdf" }?.isAttachment == true)
    }
}

@MainActor
@Suite
struct TableColumnTests {
    private let model = AppModel(listViews: ListViewMemory(defaults: nil))

    @Test
    func columnsFollowTheTypeFieldsBetweenTitleAndTagsAndUpdated() {
        let papers = TableColumns.all(for: model.fields(for: .paper)).map(\.id)
        #expect(
            papers == [
                "title", "field.authors", "field.year", "field.venue", "field.url", "field.arxiv_id", "field.doi",
                "field.directions", "field.method", "field.metric", "field.stance", "field.status", "tags", "updated",
            ]
        )
        let ideas = TableColumns.all(for: model.fields(for: .idea)).map(\.id)
        #expect(ideas == ["title", "field.status", "field.directions", "field.pipeline_stage", "tags", "updated"])
        let directions = TableColumns.all(for: model.fields(for: .direction)).map(\.id)
        #expect(directions == ["title", "tags", "updated"])
    }

    @Test
    func columnTitlesComeFromTheFieldLabels() {
        let columns = TableColumns.all(for: model.fields(for: .paper))
        #expect(columns.first?.title == String(localized: "Title"))
        #expect(columns.first { $0.id == "field.url" }?.title == DisplayText.fieldName("url"))
        #expect(columns.last?.title == String(localized: "Updated"))
    }

    @Test
    func hiddenColumnsDisappearButTheTitleStays() {
        let all = TableColumns.all(for: model.fields(for: .idea))
        let visible = TableColumns.visible(all, hiding: ["title", "field.directions", "updated"])
        #expect(visible.map(\.id) == ["title", "field.status", "field.pipeline_stage", "tags"])
    }

    @Test
    func theTitleColumnTakesTheRoomThatIsLeft() {
        let columns = TableColumns.all(for: model.fields(for: .idea))
        let fixed = columns.filter { $0.content != .title }.map(\.width).reduce(0, +)
        let roomy = TableLayout.widths(for: columns, available: 1400)
        #expect(roomy["title"] == 1400 - fixed - TableLayout.rowInset * 2)
        #expect(roomy.total == 1400)
        let narrow = TableLayout.widths(for: columns, available: 300)
        #expect(narrow["title"] == TableColumns.titleMinimumWidth)
        #expect(narrow.total > 300)
    }

    @Test
    func kindsWithoutATableEditorFallBackToReadOnlyText() {
        #expect(FieldKindTraits.of(.text).editor == .text)
        #expect(FieldKindTraits.of(.integer).editor == .integer)
        #expect(FieldKindTraits.of(.choice).editor == .choice)
        #expect(FieldKindTraits.of(.list).editor == .list)
        #expect(FieldKindTraits.of(.longText).editor == .readOnly)
        #expect(!FieldKindTraits.of(.longText).showsInTable)
        #expect(FieldKindTraits.unknown.editor == .readOnly)
        #expect(FieldKindTraits.unknown.showsInTable)
    }
}

@MainActor
@Suite
struct TableSortingTests {
    private let columns = TableColumns.all(
        for: AppModel(listViews: ListViewMemory(defaults: nil)).fields(for: .paper)
    )

    private let papers = [
        listSummary(
            "a",
            title: "Attention",
            fields: [
                Field(name: "year", value: .integer(value: 2017)), Field(name: "status", value: .text(value: "read")),
            ],
            tags: ["transformers"],
            updated: "2026-12-03T09:00:00Z"
        ),
        listSummary(
            "b",
            title: "BERT",
            fields: [
                Field(name: "year", value: .integer(value: 2019)),
                Field(name: "status", value: .text(value: "to_read")),
            ],
            updated: "2026-12-05T09:00:00Z"
        ),
        listSummary(
            "c",
            title: "Chinchilla",
            fields: [Field(name: "status", value: .text(value: "reading"))],
            tags: ["scaling"],
            updated: "2026-11-30T09:00:00Z"
        ),
        listSummary(
            "d",
            title: "Distillation",
            fields: [
                Field(name: "year", value: .integer(value: 2019)),
                Field(name: "status", value: .text(value: "reading")),
            ],
            updated: "2026-12-01T09:00:00Z"
        ),
    ]

    private func order(_ sort: TableSort) -> [String] {
        TableSorting.sorted(Array(papers.reversed()), by: sort, in: columns).map(\.id)
    }

    @Test
    func titlesSortInBothDirections() {
        #expect(order(.byTitle) == ["a", "b", "c", "d"])
        #expect(order(TableSort(column: "title", ascending: false)) == ["d", "c", "b", "a"])
    }

    @Test
    func numbersSortByValueWithEmptyValuesLast() {
        #expect(order(TableSort(column: "field.year", ascending: true)) == ["a", "b", "d", "c"])
        #expect(order(TableSort(column: "field.year", ascending: false)) == ["b", "d", "a", "c"])
    }

    @Test
    func choicesSortInTheOrderOfTheirChoices() {
        #expect(order(TableSort(column: "field.status", ascending: true)) == ["b", "c", "d", "a"])
        #expect(order(TableSort(column: "field.status", ascending: false)) == ["a", "c", "d", "b"])
    }

    @Test
    func tagsAndUpdatedSortToo() {
        #expect(order(TableSort(column: "tags", ascending: true)) == ["c", "a", "b", "d"])
        #expect(order(TableSort(column: "updated", ascending: false)) == ["b", "a", "d", "c"])
    }

    @Test
    func clickingAHeaderSortsByItAndClickingAgainReverses() {
        let byYear = TableSort.byTitle.choosing("field.year")
        #expect(byYear == TableSort(column: "field.year", ascending: true))
        #expect(byYear.choosing("field.year") == TableSort(column: "field.year", ascending: false))
        #expect(byYear.choosing("title") == .byTitle)
    }

    @Test
    func anUnknownSortColumnFallsBackToTitles() {
        #expect(order(TableSort(column: "field.gone", ascending: true)) == ["a", "b", "c", "d"])
    }

    @Test
    func arrowKeysStepThroughTheRowsAndStopAtTheEnds() {
        let ids = ["a", "b", "c"]
        #expect(TableNavigation.move(from: nil, by: 1, in: ids) == "a")
        #expect(TableNavigation.move(from: nil, by: -1, in: ids) == "c")
        #expect(TableNavigation.move(from: "a", by: 1, in: ids) == "b")
        #expect(TableNavigation.move(from: "c", by: 1, in: ids) == "c")
        #expect(TableNavigation.move(from: "a", by: -1, in: ids) == "a")
        #expect(TableNavigation.move(from: "gone", by: 1, in: ids) == "a")
        #expect(TableNavigation.move(from: "a", by: 1, in: []) == nil)
    }

    @Test
    func updatedTimesAreReadFromTheirTimestamps() throws {
        let date = try #require(UpdatedStamp.date("2026-12-03T09:00:00Z"))
        #expect(UpdatedStamp.date("2026-12-03T12:00:00+03:00") == date)
        #expect(UpdatedStamp.date("2026-12-03") != nil)
        #expect(UpdatedStamp.date("yesterday") == nil)
        #expect(UpdatedStamp.display("yesterday") == "yesterday")
    }
}

@MainActor
@Suite
struct ListFilterTests {
    private let items = [
        listSummary("a", title: "Homogenization of ideas", tags: ["creativity", "diversity"]),
        listSummary("b", title: "Pluralistic alignment", tags: ["alignment"]),
        listSummary("c", title: "Creative writing with models", tags: []),
    ]

    private func ids(_ query: String) -> [String] {
        ListFilter(query).apply(to: items).map(\.id)
    }

    @Test
    func plainTextMatchesTitlesAndTags() {
        #expect(ids("") == ["a", "b", "c"])
        #expect(ids("  ") == ["a", "b", "c"])
        #expect(ids("creativ") == ["a", "c"])
        #expect(ids("ALIGN") == ["b"])
    }

    @Test
    func aHashWordKeepsOnlyObjectsWithThatTag() {
        #expect(ids("#creativity") == ["a"])
        #expect(ids("#Creat") == ["a"])
        #expect(ids("#alignment") == ["b"])
        #expect(ids("#missing") == [])
        #expect(ids("#creativity #diversity") == ["a"])
        #expect(ids("#creativity pluralistic") == [])
        #expect(ids("homogenization #diversity") == ["a"])
        #expect(ids("#") == [])
    }

    @Test
    func theListModelFiltersWithTheSameRules() async throws {
        let space = try await ListTestSpace.make()
        defer {
            space.remove()
        }
        _ = try await space.create(.idea, "Collect rare strategies", tags: ["active-learning"])
        _ = try await space.create(.idea, "Measure diversity", tags: ["metrics"])
        let list = ObjectListModel()
        await list.load(client: try space.client(), selection: .objects(.idea))
        #expect(list.visibleItems.count == 2)
        list.searchText = "#metrics"
        #expect(list.visibleItems.map(\.title) == ["Measure diversity"])
        list.searchText = "rare"
        #expect(list.visibleItems.map(\.title) == ["Collect rare strategies"])
    }
}

@MainActor
@Suite
struct KanbanGroupingTests {
    private let model = AppModel(listViews: ListViewMemory(defaults: nil))

    private func field(_ name: String, of type: ObjectType) throws -> TypeField {
        try #require(model.fields(for: type).first { $0.name == name })
    }

    private func idea(_ id: String, status: String?, stage: String? = nil, directions: [String] = []) -> ObjectSummary {
        var fields: [Field] = []
        if let status {
            fields.append(Field(name: "status", value: .text(value: status)))
        }
        if !directions.isEmpty {
            fields.append(Field(name: "directions", value: .list(values: directions)))
        }
        if let stage {
            fields.append(Field(name: "pipeline_stage", value: .text(value: stage)))
        }
        return listSummary(id, title: "Idea \(id)", type: .idea, fields: fields)
    }

    @Test
    func everyChoiceGetsALaneInOrder() throws {
        let status = try field("status", of: .idea)
        let items = [idea("a", status: "tested"), idea("b", status: "raw"), idea("c", status: "raw")]
        let lanes = KanbanGrouping.lanes(for: items, by: status) { $0.fields.value(named: "status") }
        #expect(lanes.map(\.value) == ["raw", "developing", "tested", "dropped"])
        #expect(lanes.map(\.title) == ["raw", "developing", "tested", "dropped"].map(DisplayText.choice))
        #expect(lanes.map { $0.items.map(\.id) } == [["b", "c"], [], ["a"], []])
    }

    @Test
    func aNoValueLaneAppearsOnlyWhenSomethingHasNoValue() throws {
        let stage = try field("pipeline_stage", of: .idea)
        let staged = [idea("a", status: "raw", stage: "collect"), idea("b", status: "raw", stage: "train")]
        let full = KanbanGrouping.lanes(for: staged, by: stage) { $0.fields.value(named: "pipeline_stage") }
        #expect(!full.contains { $0.id == KanbanGrouping.noValueID })

        let mixed = staged + [idea("c", status: "raw"), idea("d", status: "raw", stage: "nonsense")]
        let lanes = KanbanGrouping.lanes(for: mixed, by: stage) { $0.fields.value(named: "pipeline_stage") }
        #expect(lanes.first?.id == KanbanGrouping.noValueID)
        #expect(lanes.first?.value == nil)
        #expect(lanes.first?.title == String(localized: "No value"))
        #expect(lanes.first?.items.map(\.id) == ["c", "d"])
        #expect(lanes.dropFirst().map(\.value) == ["diagnose", "gaps", "collect", "train", "measure"])
    }

    @Test
    func pendingValuesMoveCardsBeforeTheListReloads() throws {
        let status = try field("status", of: .idea)
        let items = [idea("a", status: "raw"), idea("b", status: "raw")]
        let lanes = KanbanGrouping.lanes(for: items, by: status) { summary in
            summary.id == "a" ? .text(value: "dropped") : summary.fields.value(named: "status")
        }
        #expect(lanes.first { $0.value == "dropped" }?.items.map(\.id) == ["a"])
        #expect(lanes.first { $0.value == "raw" }?.items.map(\.id) == ["b"])
    }

    @Test
    func cardsShowUpToTwoOtherFieldsThatHaveValues() throws {
        let status = try field("status", of: .idea)
        let fields = model.fields(for: .idea)
        let full = idea("a", status: "raw", stage: "train", directions: ["Alignment", "Diversity"])
        let details = KanbanGrouping.cardDetails(of: full, fields: fields, groupedBy: status) {
            full.fields.value(named: $0)
        }
        #expect(details.map(\.id) == ["directions", "pipeline_stage"])
        #expect(details.map(\.value) == ["Alignment, Diversity", DisplayText.choice("train")])

        let bare = idea("b", status: "raw")
        #expect(KanbanGrouping.cardDetails(of: bare, fields: fields, groupedBy: status) { bare.fields.value(named: $0) }.isEmpty)

        let paperFields = model.fields(for: .paper)
        let paper = listSummary(
            "p",
            title: "Paper",
            fields: [
                Field(name: "authors", value: .list(values: ["Ada"])), Field(name: "year", value: .integer(value: 2024)),
                Field(name: "venue", value: .text(value: "NeurIPS")), Field(name: "pdf", value: .text(value: "a.pdf")),
            ]
        )
        let paperDetails = KanbanGrouping.cardDetails(
            of: paper,
            fields: paperFields,
            groupedBy: try field("stance", of: .paper)
        ) { paper.fields.value(named: $0) }
        #expect(paperDetails.map(\.id) == ["authors", "year"])
    }

    @Test
    func onlyChoiceFieldsGroupCards() throws {
        #expect(KanbanGrouping.canGroup(by: try field("status", of: .idea)))
        #expect(!KanbanGrouping.canGroup(by: try field("directions", of: .idea)))
        #expect(!KanbanGrouping.canGroup(by: try field("year", of: .paper)))
        let stance = try field("stance", of: .paper)
        #expect(KanbanGrouping.fieldValue(forLane: "neutral", in: stance) == .text(value: "neutral"))
        #expect(KanbanGrouping.fieldValue(forLane: nil, in: stance) == nil)
    }
}

@MainActor
@Suite
struct FieldInputTests {
    private let model = AppModel(listViews: ListViewMemory(defaults: nil))

    private func field(_ name: String, of type: ObjectType = .paper) throws -> TypeField {
        try #require(model.fields(for: type).first { $0.name == name })
    }

    @Test
    func typedValuesAreReadByKind() throws {
        let year = try field("year")
        #expect(FieldInput.parse(" 2024 ", for: year) == .set(.integer(value: 2024)))
        #expect(FieldInput.parse("", for: year) == .clear)
        #expect(FieldInput.parse("soon", for: year) == .invalid)

        let venue = try field("venue")
        #expect(FieldInput.parse("  NeurIPS ", for: venue) == .set(.text(value: "NeurIPS")))
        #expect(FieldInput.parse("   ", for: venue) == .clear)

        let status = try field("status")
        #expect(FieldInput.parse("READ", for: status) == .set(.text(value: "read")))
        #expect(FieldInput.parse(DisplayText.choice("to_read"), for: status) == .set(.text(value: "to_read")))
        #expect(FieldInput.parse("finished", for: status) == .invalid)

        let authors = try field("authors")
        #expect(FieldInput.parse("Ada, Grace , Ada,", for: authors) == .set(.list(values: ["Ada", "Grace"])))
        #expect(FieldInput.parse(" , ", for: authors) == .clear)

        let abstract = try field("abstract")
        #expect(FieldInput.parse("Anything", for: abstract) == .invalid)
    }

    @Test
    func valuesAreShownWithTheirLabels() throws {
        #expect(FieldDisplay.text(of: .text(value: "to_read"), in: try field("status")) == DisplayText.choice("to_read"))
        #expect(FieldDisplay.text(of: .integer(value: 2024), in: try field("year")) == "2024")
        #expect(FieldDisplay.text(of: .list(values: ["Ada", "Grace"]), in: try field("authors")) == "Ada, Grace")
        #expect(FieldDisplay.text(of: nil, in: try field("venue")) == "")
    }
}

@Suite
struct WideListLayoutTests {
    @Test
    func theDetailSitsBesideTheTableWhenThereIsRoomAndOverItWhenThereIsNot() {
        #expect(WideListLayout.detailPlacement(windowWidth: 1440, showsDetail: false, isListCollapsed: false) == .none)
        #expect(WideListLayout.detailPlacement(windowWidth: 1440, showsDetail: true, isListCollapsed: false) == .beside)
        #expect(WideListLayout.detailPlacement(windowWidth: 1440, showsDetail: true, isListCollapsed: true) == .alone)
        #expect(WideListLayout.detailPlacement(windowWidth: 1100, showsDetail: true, isListCollapsed: false) == .overlay)
        #expect(WideListLayout.detailPlacement(windowWidth: 1100, showsDetail: true, isListCollapsed: true) == .overlay)
        #expect(WideListLayout.detailPlacement(windowWidth: 900, showsDetail: false, isListCollapsed: false) == .none)
    }

    @Test
    func theDetailNeverGetsNarrowerThanTheListModeDetail() {
        #expect(WideListLayout.detailWidth(windowWidth: 1280) == AtlasMetrics.minimumDetailWidth)
        #expect(WideListLayout.detailWidth(windowWidth: 3000) == WideListLayout.maximumDetailWidth)
        let stage = WideListLayout.stageWidth(windowWidth: 1280)
        #expect(stage - WideListLayout.detailWidth(windowWidth: 1280) - AtlasMetrics.gap >= WideListLayout.minimumListWidth)
        #expect(WideListLayout.overlayWidth(windowWidth: 900) <= WideListLayout.stageWidth(windowWidth: 900))
    }
}

@Suite
struct ListViewLocalizationTests {
    @Test
    func theViewsSpeakRussian() throws {
        let path = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let russian = try #require(Bundle(path: path))
        let expectations = [
            "List": "Список",
            "Table": "Таблица",
            "Kanban": "Канбан",
            "Updated": "Изменено",
            "No value": "Без значения",
            "Group by": "Группировать по",
            "Show All Columns": "Показать все столбцы",
            "Move to": "Переместить в",
        ]
        for (key, translation) in expectations {
            #expect(russian.localizedString(forKey: key, value: nil, table: nil) == translation)
        }
        let conflict = russian.localizedString(
            forKey: "“%@” was changed elsewhere, so this change was not saved. The list now shows the latest version.",
            value: nil,
            table: nil
        )
        #expect(String(format: conflict, "Энтропия").hasPrefix("«Энтропия» изменили"))
        let reason = russian.localizedString(
            forKey: "Kanban needs a field with choices, such as a status, to group cards by.",
            value: nil,
            table: nil
        )
        #expect(reason.hasPrefix("Для канбана"))
    }
}
