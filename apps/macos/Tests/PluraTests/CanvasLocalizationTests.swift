import AppKit
import Foundation
import Testing

@testable import Plura

@Suite
struct CanvasLocalizationTests {
    func table(_ localization: String) -> [String: String] {
        guard let path = Bundle.main.path(forResource: "Canvas", ofType: "strings", inDirectory: nil, forLocalization: localization),
              let table = NSDictionary(contentsOfFile: path) as? [String: String]
        else { return [:] }
        return table
    }

    @Test
    func everyCanvasStringHasEnglishAndRussian() {
        let english = table("en")
        let russian = table("ru")
        #expect(!english.isEmpty)
        #expect(Set(english.keys) == Set(russian.keys))
        for (key, value) in russian {
            #expect(!value.isEmpty, "missing Russian for \(key)")
        }
    }

    @Test
    func noLongDashAnywhere() {
        for value in Array(table("en").values) + Array(table("ru").values) {
            #expect(!value.contains("\u{2014}"))
        }
    }

    @Test
    func codeUsesKeysThatExistInTheCatalog() {
        let english = table("en")
        let used = [
            CanvasStrings.Undo.move, CanvasStrings.Undo.delete, CanvasStrings.Menu.groupInSection,
            CanvasStrings.Controls.zoomToFit, CanvasStrings.Content.emptyTitle, CanvasStrings.Accessibility.board,
        ]
        for value in used {
            #expect(english.values.contains(value), "\(value) is not in the catalog")
        }
        #expect(CanvasStrings.Accessibility.note("Hello") == "Note: Hello")
        #expect(CanvasStrings.Accessibility.arrow(from: "A", to: "B") == "Arrow from A to B")
    }

    @Test
    func russianFormatsKeepTheirArguments() throws {
        let russianPath = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let russian = try #require(Bundle(path: russianPath))
        let format = russian.localizedString(forKey: "Arrow from %@ to %@", value: nil, table: "Canvas")
        #expect(String(format: format, "A", "B") == "Стрелка от «A» к «B»")
        #expect(russian.localizedString(forKey: "undo.move", value: nil, table: "Canvas") == "перемещение")
    }
}
