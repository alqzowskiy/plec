import Foundation
import Testing

@testable import Plura

@Suite
struct CaptureLocalizationTests {
    private func table(_ localization: String) -> [String: String] {
        guard
            let path = Bundle.main.path(
                forResource: "Capture",
                ofType: "strings",
                inDirectory: nil,
                forLocalization: localization
            ),
            let table = NSDictionary(contentsOfFile: path) as? [String: String]
        else {
            return [:]
        }
        return table
    }

    private func russian() throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private var everyString: [String] {
        [
            CaptureStrings.Panel.title, CaptureStrings.Panel.placeholder, CaptureStrings.Panel.editorLabel,
            CaptureStrings.Panel.saveTo, CaptureStrings.Panel.idea, CaptureStrings.Panel.paper,
            CaptureStrings.Panel.paperDoi, CaptureStrings.Panel.askingDoi,
            CaptureStrings.Panel.savingIdea, CaptureStrings.Panel.askingArxiv, CaptureStrings.Panel.chooseSpace,
            CaptureStrings.Panel.saveHelp, CaptureStrings.Panel.needsSpaceTitle,
            CaptureStrings.Panel.needsSpaceMessage, CaptureStrings.Panel.openPlura,
            CaptureStrings.Menu.newCapture, CaptureStrings.Menu.openPlura, CaptureStrings.Menu.spaces,
            CaptureStrings.Menu.quit, CaptureStrings.Inbox.title, CaptureStrings.Inbox.done,
            CaptureStrings.Inbox.doneHelp, CaptureStrings.Inbox.showAll(7), CaptureStrings.Settings.tab,
            CaptureStrings.Settings.enable, CaptureStrings.Settings.shortcut, CaptureStrings.Settings.recording,
            CaptureStrings.Settings.recorderHint, CaptureStrings.Settings.reset,
            CaptureStrings.Settings.needsModifier, CaptureStrings.Settings.needsKey,
            CaptureStrings.Settings.taken("X"), CaptureStrings.Settings.failed("X", code: 1),
            CaptureStrings.Settings.shortcutFooter, CaptureStrings.Settings.showMenuBar,
            CaptureStrings.Settings.menuBarFooter, CaptureStrings.Errors.missingFolder,
            CaptureStrings.Errors.noSpace,
        ]
    }

    @Test
    func everyCaptureStringHasEnglishAndRussian() {
        let english = table("en")
        let russian = table("ru")
        #expect(english.count >= 30)
        #expect(Set(english.keys) == Set(russian.keys))
        for (key, value) in russian {
            #expect(!value.isEmpty, "missing Russian for \(key)")
            #expect(value != english[key], "Russian equals English for \(key)")
        }
    }

    @Test
    func noLongDashAnywhere() {
        let merged = table("en").merging(table("ru"), uniquingKeysWith: { first, _ in first })
        for (key, value) in merged {
            #expect(!key.contains("\u{2014}") && !value.contains("\u{2014}"), "\(key)")
        }
        for value in everyString {
            #expect(!value.contains("\u{2014}"), "\(value)")
        }
    }

    @Test
    func englishValuesAreTheirOwnKeys() {
        for (key, value) in table("en") {
            #expect(key == value, "\(key)")
        }
    }

    @Test
    func codeUsesOnlyKeysThatExistInTheCatalog() {
        let english = table("en")
        let formats = [
            CaptureStrings.Inbox.showAll(7), CaptureStrings.Settings.taken("X"),
            CaptureStrings.Settings.failed("X", code: 1),
        ]
        for value in everyString where !formats.contains(value) {
            #expect(english[value] != nil, "\(value) is not in the catalog")
        }
        #expect(english["Show all %lld"] != nil)
        #expect(english["Another app already uses %@. Choose a different shortcut."] != nil)
        #expect(english["Plura could not register %@ (error %lld)."] != nil)
        #expect(CaptureStrings.Inbox.showAll(7).contains("7"))
        #expect(CaptureStrings.Settings.taken("\u{2325}Space").contains("\u{2325}Space"))
    }

    @Test
    func theRussianCatalogReadsNaturally() throws {
        let bundle = try russian()
        func ru(_ key: String) -> String {
            bundle.localizedString(forKey: key, value: nil, table: "Capture")
        }
        #expect(ru("Idea in") == "Идея в")
        #expect(ru("Import paper from arXiv into") == "Импорт статьи с arXiv в")
        #expect(ru("Save to") == "Сохранить в")
        #expect(ru("Inbox") == "Входящие")
        #expect(ru("Done") == "Готово")
        #expect(ru("Open Plura") == "Открыть Plura")
    }

    @Test
    func russianFormatsKeepTheirArguments() throws {
        let bundle = try russian()
        let taken = bundle.localizedString(
            forKey: "Another app already uses %@. Choose a different shortcut.",
            value: nil,
            table: "Capture"
        )
        #expect(String(format: taken, "\u{2325}Space") == "Сочетание \u{2325}Space уже занято другим приложением. Выберите другое.")
        let failed = bundle.localizedString(
            forKey: "Plura could not register %@ (error %lld).",
            value: nil,
            table: "Capture"
        )
        #expect(String(format: failed, "\u{2325}Space", -50) == "Не удалось зарегистрировать \u{2325}Space (ошибка -50).")
        let showAll = bundle.localizedString(forKey: "Show all %lld", value: nil, table: "Capture")
        #expect(String(format: showAll, 12) == "Показать все: 12")
    }
}
