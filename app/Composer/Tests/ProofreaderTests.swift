import Foundation
import Testing

@testable import Composer

/// The marks a bad splice leaves are what the proofreader must catch.
@Suite("Spelling and grammar")
struct ProofreaderTests {
    private func kinds(_ text: String) -> [ProofIssue.Kind] {
        Proofreader.mechanical(text).map(\.kind)
    }

    private func repaired(_ text: String) -> String {
        var out = text as NSString
        for issue in Proofreader.mechanical(text).reversed() {
            if let s = issue.suggestion { out = out.replacingCharacters(in: issue.range, with: s) as NSString }
        }
        return out as String
    }

    @Test("A doubled word is caught and repaired")
    func doubledWord() {
        #expect(kinds("Last year the company the company raised money.").isEmpty == false)
        #expect(kinds("We met the the team.") == [.doubledWord])
        #expect(repaired("We met the the team.") == "We met the team.")
        #expect(repaired("Prices rose 3% in in May.") == "Prices rose 3% in May.")
    }

    @Test("A doubled word that is good English is left alone")
    func fineDoubled() {
        #expect(kinds("He said that that was all, and she had had enough.").isEmpty)
    }

    @Test("Stray and missing spaces are caught")
    func spacing() {
        #expect(repaired("He said it  works well.") == "He said it works well.")
        #expect(repaired("In 2010 it shipped , then grew .") == "In 2010 it shipped, then grew.")
        #expect(repaired("It shipped,then grew.It sold.") == "It shipped, then grew. It sold.")
    }

    @Test("Doubled punctuation is caught")
    func punctuation() {
        #expect(repaired("It was fast.. Then it slowed.") == "It was fast. Then it slowed.")
        #expect(repaired("It was fast,. Then it slowed.") == "It was fast. Then it slowed.")
        #expect(repaired("First,, second.") == "First, second.")
    }

    @Test("Clean copy, ellipses, initials, decimals and addresses raise nothing")
    func clean() {
        #expect(kinds("The U.S. economy grew 2.5% in 2024. Wait... it slowed, see example.com for more.").isEmpty)
    }

    @Test("macOS's checker finds a typo")
    func systemSpelling() {
        let issues = Proofreader.check("The model was recieved well.")
        #expect(issues.contains { $0.kind == .spelling && $0.found == "recieved" })
    }
}
