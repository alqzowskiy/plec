import Foundation
import PlecCore
import Testing

@testable import Plec

@Suite
struct LocalizationTests {
    private func russianBundle() throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test
    func russianTranslationsShipInTheBundle() throws {
        let russian = try russianBundle()
        let expectations = [
            "Papers": "Статьи",
            "Move to Trash": "В корзину",
            "Import Paper…": "Импорт статьи…",
            "Connect…": "Подключить…",
            "Settings": "Настройки",
            "Settings…": "Настройки…",
            "Cancelling…": "Отмена…",
        ]
        for (key, translation) in expectations {
            #expect(russian.localizedString(forKey: key, value: nil, table: nil) == translation)
        }
    }

    @Test
    func noTranslationUsesTheLongDash() throws {
        let russian = try russianBundle()
        let catalog = try #require(russian.url(forResource: "Localizable", withExtension: "strings"))
        let table = try #require(NSDictionary(contentsOf: catalog) as? [String: String])
        #expect(table.count > 100)
        for (key, value) in table {
            #expect(!key.contains("\u{2014}") && !value.contains("\u{2014}"), "\(key)")
        }
    }
}
