import Foundation
import Testing

@testable import Plura

@Suite
struct CaptureIntentTests {
    private struct Idea {
        let title: String
        let body: String
        let tags: [String]
    }

    private func idea(_ input: String) -> Idea? {
        guard let intent = CaptureIntent.parse(input), case .idea(let title, let body) = intent.kind else {
            return nil
        }
        return Idea(title: title, body: body, tags: intent.tags)
    }

    private func reference(_ input: String) -> String? {
        guard let intent = CaptureIntent.parse(input), case .paper(let reference) = intent.kind else {
            return nil
        }
        return reference
    }

    @Test(arguments: [
        "https://arxiv.org/abs/1706.03762",
        "http://arxiv.org/abs/1706.03762",
        "arxiv.org/abs/1706.03762",
        "www.arxiv.org/abs/1706.03762",
        "https://arxiv.org/abs/1706.03762v7",
        "https://arxiv.org/pdf/1706.03762",
        "https://arxiv.org/pdf/1706.03762.pdf",
        "https://arxiv.org/pdf/1706.03762v5.pdf",
        "arxiv.org/pdf/2401.01234v2",
        "https://export.arxiv.org/abs/2401.01234",
        "https://arxiv.org/abs/1706.03762?context=cs",
        "https://arxiv.org/abs/1706.03762#section",
        "https://arxiv.org/abs/hep-th/9901001",
        "HTTPS://ARXIV.ORG/ABS/1706.03762",
    ])
    func arxivLinksAreImported(link: String) {
        #expect(reference(link) == link)
        #expect(CaptureIntent.parse(link)?.tags == ["inbox"])
    }

    @Test(arguments: [
        "1706.03762",
        "2401.01234v2",
        "2401.0123",
        "arXiv:1706.03762",
        "ARXIV:1706.03762v3",
        "hep-th/9901001",
        "math.GT/0309136v2",
    ])
    func bareIdentifiersAreImported(identifier: String) {
        #expect(reference(identifier) == identifier)
    }

    @Test(arguments: [
        "10.1038/nature14539",
        "doi:10.1038/nature14539",
        "DOI:10.1145/3292500.3330701",
        "https://doi.org/10.1038/nature14539",
        "http://dx.doi.org/10.1038/nature14539",
        "https://www.doi.org/10.1109/5.771073",
        "doi.org/10.48550/arXiv.1706.03762",
        "10.1000.10/abc-def_(1)",
    ])
    func doisAreImported(doi: String) {
        #expect(reference(doi) == doi)
        #expect(CaptureIntent.parse(doi)?.paperSource == .doi)
    }

    @Test
    func theSourceOfAPaperIsKnown() {
        #expect(CaptureIntent.parse("1706.03762")?.paperSource == .arxiv)
        #expect(CaptureIntent.parse("https://arxiv.org/abs/1706.03762")?.paperSource == .arxiv)
        #expect(CaptureIntent.parse("10.1038/nature14539")?.paperSource == .doi)
        #expect(CaptureIntent.parse("just a thought")?.paperSource == nil)
    }

    @Test
    func tagsAndWhitespaceAroundADoiAreHandled() {
        let intent = CaptureIntent.parse("  doi:10.1038/nature14539 #reading\n")
        #expect(intent?.kind == .paper(reference: "doi:10.1038/nature14539"))
        #expect(intent?.tags == ["reading", "inbox"])
    }

    @Test(arguments: [
        "10.1038/nature14539 is a good one",
        "see https://doi.org/10.1038/nature14539",
        "10.1038",
        "10.1038/",
        "10.12/abc",
        "10.1234567890/abc",
        "10..1234/abc",
        "11.1038/nature14539",
        "https://example.com/10.1038/nature14539",
        "version 10.5/3",
        "3.14/2",
    ])
    func textThatOnlyResemblesADoiIsAnIdea(input: String) {
        #expect(reference(input) == nil)
        #expect(idea(input) != nil)
    }

    @Test
    func surroundingWhitespaceIsTrimmedFromTheReference() {
        #expect(reference("  1706.03762  ") == "1706.03762")
        #expect(reference("\n\nhttps://arxiv.org/abs/1706.03762\n") == "https://arxiv.org/abs/1706.03762")
        #expect(reference("\t2401.01234v2\r\n") == "2401.01234v2")
    }

    @Test(arguments: [
        "1706.03762 great paper",
        "read https://arxiv.org/abs/1706.03762 tomorrow",
        "https://example.com/abs/1706.03762",
        "https://arxiv.org/abs/",
        "https://arxiv.org/list/cs.CL/recent",
        "1706.037",
        "12345.67890",
        "17.06.03762",
        "3.14159",
        "1706.03762x",
        "arxiv",
        "v2",
    ])
    func everythingElseIsAnIdea(input: String) {
        #expect(reference(input) == nil)
        #expect(idea(input) != nil)
    }

    @Test
    func aLinkNextToOtherLinesIsAnIdea() {
        let input = "https://arxiv.org/abs/1706.03762\nhttps://arxiv.org/abs/2401.01234"
        #expect(reference(input) == nil)
        let parsed = idea(input)
        #expect(parsed?.title == "https://arxiv.org/abs/1706.03762")
        #expect(parsed?.body == "https://arxiv.org/abs/2401.01234")
    }

    @Test
    func tagsAreTakenOutOfALinkAndStillApply() {
        let intent = CaptureIntent.parse("1706.03762 #reading #nlp/transformers")
        #expect(intent?.kind == .paper(reference: "1706.03762"))
        #expect(intent?.tags == ["reading", "nlp/transformers", "inbox"])
        let before = CaptureIntent.parse("#reading\nhttps://arxiv.org/abs/1706.03762")
        #expect(before?.kind == .paper(reference: "https://arxiv.org/abs/1706.03762"))
        #expect(before?.tags == ["reading", "inbox"])
    }

    @Test
    func aSingleLineBecomesTheTitle() {
        let parsed = idea("Try contrastive loss for rare strategies")
        #expect(parsed?.title == "Try contrastive loss for rare strategies")
        #expect(parsed?.body == "")
        #expect(parsed?.tags == ["inbox"])
    }

    @Test
    func theFirstLineIsTheTitleAndTheRestIsTheBody() {
        let parsed = idea("  Title line  \nfirst body line\n\nsecond paragraph\n  ")
        #expect(parsed?.title == "Title line")
        #expect(parsed?.body == "first body line\n\nsecond paragraph")
    }

    @Test
    func leadingBlankLinesAndWindowsLineEndingsAreHandled() {
        let parsed = idea("\n\n   \nTitle\r\nbody one\r\nbody two\r\n")
        #expect(parsed?.title == "Title")
        #expect(parsed?.body == "body one\nbody two")
    }

    @Test
    func tagsBecomeTagsAndLeaveTheText() {
        let parsed = idea("Try #ml contrastive loss #rare-strategies")
        #expect(parsed?.title == "Try contrastive loss")
        #expect(parsed?.tags == ["ml", "rare-strategies", "inbox"])
    }

    @Test
    func tagsAllowDigitsUnderscoresAndSlashes() {
        let parsed = idea("Note #2024 #nlp/long_context #a-b_c")
        #expect(parsed?.title == "Note")
        #expect(parsed?.tags == ["2024", "nlp/long_context", "a-b_c", "inbox"])
    }

    @Test
    func cyrillicTagsAreRecognised() {
        let parsed = idea("Проверить #гипотеза на данных #ИИ_этика #разнообразие/метрики")
        #expect(parsed?.title == "Проверить на данных")
        #expect(parsed?.tags == ["гипотеза", "ИИ_этика", "разнообразие/метрики", "inbox"])
    }

    @Test
    func decomposedCyrillicLettersStayInsideATag() {
        let parsed = idea("Заметка #\u{0438}\u{0306}ога")
        #expect(parsed?.tags == ["\u{0438}\u{0306}ога", "inbox"])
    }

    @Test(arguments: [
        "C# is fine",
        "issue#12 is open",
        "see https://example.com/page#section",
        "# Heading",
        "## Heading",
        "100 # not a tag",
        "dash only #-",
        "slashes only #//",
    ])
    func hashesThatAreNotTagsStayInTheText(input: String) {
        let parsed = idea(input)
        #expect(parsed?.title == input)
        #expect(parsed?.tags == ["inbox"])
    }

    @Test
    func trailingPunctuationDoesNotBecomePartOfATag() {
        let parsed = idea("Fix this #bug.")
        #expect(parsed?.title == "Fix this.")
        #expect(parsed?.tags == ["bug", "inbox"])
        let bracketed = idea("Fix this (really) #bug)")
        #expect(bracketed?.tags == ["bug", "inbox"])
    }

    @Test
    func tagsOnTheirOwnLinesDisappearFromTheBody() {
        let parsed = idea("Title\n#ml #nlp\nbody text\n#late")
        #expect(parsed?.title == "Title")
        #expect(parsed?.body == "body text")
        #expect(parsed?.tags == ["ml", "nlp", "late", "inbox"])
    }

    @Test
    func aTagAtTheStartOfTheFirstLineLeavesNoGap() {
        let parsed = idea("#ml #nlp Scaling idea")
        #expect(parsed?.title == "Scaling idea")
    }

    @Test
    func inboxIsAddedOnceAndDuplicatesCollapse() {
        let parsed = idea("Note #ML #ml #inbox #Inbox")
        #expect(parsed?.tags == ["ML", "inbox"])
        let paper = CaptureIntent.parse("1706.03762 #inbox")
        #expect(paper?.tags == ["inbox"])
    }

    @Test
    func userTagsExcludeTheInboxTag() {
        let intent = CaptureIntent.parse("Note #ml")
        #expect(intent?.userTags == ["ml"])
        #expect(CaptureIntent.parse("Note")?.userTags == [])
    }

    @Test
    func aLongFirstLineIsCutAtAWordBoundary() throws {
        let line = String(repeating: "abcdefghi ", count: 20).trimmingCharacters(in: .whitespaces)
        let parsed = try #require(idea(line))
        #expect(parsed.title.count <= CaptureIntent.titleLimit)
        #expect(parsed.title.count == 119)
        #expect(parsed.title.hasSuffix("abcdefghi"))
        #expect(!parsed.body.isEmpty)
        #expect(parsed.title + " " + parsed.body == line)
    }

    @Test
    func aTitleOfExactlyTheLimitIsKept() throws {
        let line = String(repeating: "a", count: 120)
        let parsed = try #require(idea(line))
        #expect(parsed.title == line)
        #expect(parsed.body == "")
    }

    @Test
    func aSpaceRightAfterTheLimitCutsThereWithoutLosingWords() throws {
        let line = String(repeating: "a", count: 120) + " tail"
        let parsed = try #require(idea(line))
        #expect(parsed.title == String(repeating: "a", count: 120))
        #expect(parsed.body == "tail")
    }

    @Test
    func aLongWordWithoutSpacesIsCutHard() throws {
        let line = String(repeating: "a", count: 300)
        let parsed = try #require(idea(line))
        #expect(parsed.title == String(repeating: "a", count: 120))
        #expect(parsed.body == String(repeating: "a", count: 180))
    }

    @Test
    func theLimitCountsCharactersNotBytes() throws {
        let line = String(repeating: "\u{1F600}", count: 130)
        let parsed = try #require(idea(line))
        #expect(parsed.title.count == 120)
        #expect(parsed.body.count == 10)
        let cyrillic = String(repeating: "слово ", count: 40).trimmingCharacters(in: .whitespaces)
        let cut = try #require(idea(cyrillic))
        #expect(cut.title.count <= 120)
        #expect(cut.title.hasSuffix("слово"))
    }

    @Test
    func theOverflowOfALongTitleComesBeforeTheOtherLines() throws {
        let long = String(repeating: "word ", count: 40).trimmingCharacters(in: .whitespaces)
        let parsed = try #require(idea(long + "\nsecond line"))
        #expect(parsed.title.count <= 120)
        #expect(parsed.body.hasSuffix("\nsecond line"))
        let overflow = String(parsed.body.dropLast("\nsecond line".count))
        #expect(overflow.hasPrefix("word"))
        #expect(parsed.title + " " + overflow == long)
    }

    @Test(arguments: ["", " ", "   \t  ", "\n\n", " \r\n \n ", "#ml", "#ml #nlp", " #ml \n #nlp "])
    func nothingToSaveGivesNoIntent(input: String) {
        #expect(CaptureIntent.parse(input) == nil)
    }

    @Test
    func everyIntentCarriesTheInboxTag() {
        for input in ["a", "a #b", "1706.03762", "arxiv.org/abs/2401.01234v2 #x", "Title\nbody"] {
            #expect(CaptureIntent.parse(input)?.tags.contains("inbox") == true, "\(input)")
        }
    }
}
