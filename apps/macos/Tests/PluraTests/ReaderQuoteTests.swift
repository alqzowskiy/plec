import Foundation
import Testing

@testable import Plura

@Suite
struct ReaderQuoteTests {
    @Test
    func whitespaceCollapsesToSingleSpaces() {
        let raw = "  Ideas become\nmore   similar\t\tacross\r\nusers\u{00A0}\u{00A0}when  \n\n"
        #expect(QuoteFormatter.normalized(raw) == "Ideas become more similar across users when")
    }

    @Test
    func ligaturesAndSoftHyphensBecomePlainText() {
        let raw = "e\u{FB03}cient \u{FB01}ndings and a re\u{00AD}markable \u{FB02}ow"
        #expect(QuoteFormatter.normalized(raw) == "efficient findings and a remarkable flow")
    }

    @Test
    func blockHasQuoteThenEmptyLineThenPage() {
        let block = QuoteFormatter.block(text: "Different users tend\nto produce   less", pageNumber: 12)
        #expect(block == "> Different users tend to produce less\n\n(p. 12)")
    }

    @Test
    func appendingLeavesAnEmptyLineBeforeTheQuote() {
        let block = QuoteFormatter.block(text: "a quote", pageNumber: 3)
        #expect(
            QuoteFormatter.appending(block, to: "My notes.\n")
                == "My notes.\n\n> a quote\n\n(p. 3)\n"
        )
        #expect(
            QuoteFormatter.appending(block, to: "My notes.\n\n\n  ")
                == "My notes.\n\n> a quote\n\n(p. 3)\n"
        )
        #expect(
            QuoteFormatter.appending(block, to: "My notes.")
                == "My notes.\n\n> a quote\n\n(p. 3)\n"
        )
    }

    @Test
    func appendingToAnEmptyBodyStartsWithTheQuote() {
        let block = QuoteFormatter.block(text: "first", pageNumber: 1)
        #expect(QuoteFormatter.appending(block, to: "") == "> first\n\n(p. 1)\n")
        #expect(QuoteFormatter.appending(block, to: "\n\n") == "> first\n\n(p. 1)\n")
    }

    @Test
    func consecutiveQuotesStaySeparated() {
        let first = QuoteFormatter.appending(QuoteFormatter.block(text: "one", pageNumber: 2), to: "")
        let both = QuoteFormatter.appending(QuoteFormatter.block(text: "two", pageNumber: 5), to: first)
        #expect(both == "> one\n\n(p. 2)\n\n> two\n\n(p. 5)\n")
    }
}
