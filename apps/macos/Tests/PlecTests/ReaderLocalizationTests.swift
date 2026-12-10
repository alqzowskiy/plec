import Foundation
import Testing

@testable import Plec

@Suite
struct ReaderLocalizationTests {
    private func table(_ localization: String) -> [String: String] {
        guard
            let path = Bundle.main.path(
                forResource: "Reader",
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

    private func russianBundle() throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test
    func everyReaderStringHasEnglishAndRussian() {
        let english = table("en")
        let russian = table("ru")
        #expect(english.count > 50)
        #expect(Set(english.keys) == Set(russian.keys))
        for (key, value) in russian {
            #expect(!value.isEmpty, "missing Russian for \(key)")
        }
    }

    @Test
    func noLongDashAnywhere() {
        for (key, value) in table("en").merging(table("ru"), uniquingKeysWith: { first, _ in first }) {
            #expect(!key.contains("\u{2014}") && !value.contains("\u{2014}"), "\(key)")
        }
        for value in table("ru").values {
            #expect(!value.contains("\u{2014}"))
        }
    }

    @Test
    func codeUsesKeysThatExistInTheCatalog() {
        let english = Set(table("en").values)
        let used = [
            ReaderStrings.Entry.read, ReaderStrings.Toolbar.highlight, ReaderStrings.Toolbar.addToNote,
            ReaderStrings.States.missingTitle, ReaderStrings.States.lockedTitle, ReaderStrings.Banners.noTextLayer,
            ReaderStrings.Sidebar.highlights, ReaderStrings.Notices.quoteAdded, HighlightColor.pink.title,
            ReaderStrings.Pane.attachPDF, ReaderStrings.Pane.downloadPDF, ReaderStrings.Pane.noPDFTitle,
            ReaderStrings.Pane.noPDFMessage, ReaderStrings.Pane.noPDFArxivMessage, ReaderStrings.Pane.downloadingTitle,
            ReaderStrings.Pane.waitingTitle, ReaderStrings.Pane.failedTitle, ReaderStrings.Pane.tryAgain,
            ReaderStrings.Pane.showPDF, ReaderStrings.Pane.hidePDF, ReaderStrings.Pane.openInWindow,
        ]
        for value in used {
            #expect(english.contains(value), "\(value) is not in the catalog")
        }
        #expect(ReaderStrings.Toolbar.pagePosition(3, of: 12) == "Page 3 of 12")
        #expect(ReaderStrings.Sidebar.page(7) == "p. 7")
        #expect(ReaderStrings.Find.position(2, of: 9) == "2 of 9")
    }

    @Test
    func russianReadsNaturallyAndKeepsArguments() throws {
        let russian = try russianBundle()
        func localized(_ key: String) -> String {
            russian.localizedString(forKey: key, value: nil, table: "Reader")
        }
        #expect(localized("Read") == "Читать")
        #expect(localized("Add to Note") == "Добавить в заметку")
        #expect(localized("Highlights") == "Выделения")
        #expect(String(format: localized("Page %lld of %lld"), 3, 12) == "Страница 3 из 12")
        #expect(localized("Attach PDF…") == "Прикрепить PDF…")
        #expect(localized("Download PDF") == "Скачать PDF")
        #expect(localized("No PDF yet") == "PDF пока нет")
        #expect(String(format: localized("%@ of %@"), "1,2 МБ", "3,4 МБ") == "1,2 МБ из 3,4 МБ")
        #expect(String(format: localized("Highlight on page %lld: %@"), 5, "текст") == "Выделение на странице 5: текст")
        #expect(String(format: localized("It should be at %@. It may have been moved, renamed or deleted."), "A/b.pdf")
            .hasPrefix("Он должен лежать здесь: A/b.pdf."))
    }
}
