import Foundation
import Testing

@testable import Composer

/// Accepting a fact-check correction changes only the intended words.
///
/// `naive` is what the app used to do: find the claim from the top of the draft and paste the
/// correction over it whole. Each case shows the copy that produced, then the copy now.
@Suite("Applying a correction")
struct CorrectionSpliceTests {
    private func naive(_ text: String, claim: String, correction: String) -> String {
        let r = (text as NSString).range(of: claim)
        return (text as NSString).replacingCharacters(in: r, with: correction)
    }

    private func applied(_ text: String, claim: String, correction: String, near hint: Int? = nil) -> String {
        guard let range = CorrectionSplice.locate(claim, in: text, near: hint) else { return text }
        guard let edit = CorrectionSplice.edit(replacing: range, with: correction, in: text) else { return text }
        return (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    @Test("A full stop the draft already has is not doubled")
    func noDoubledFullStop() {
        let text = "SQLite added WAL mode in 2011. It was fast."
        let claim = "SQLite added WAL mode in 2011", fix = "SQLite added WAL mode in 2010."
        #expect(naive(text, claim: claim, correction: fix) == "SQLite added WAL mode in 2010.. It was fast.")
        #expect(applied(text, claim: claim, correction: fix) == "SQLite added WAL mode in 2010. It was fast.")
    }

    @Test("A full stop the correction leaves off is kept")
    func keepsFullStop() {
        let text = "It shipped in 2011. Then it grew."
        let claim = "It shipped in 2011.", fix = "It shipped in 2010"
        #expect(naive(text, claim: claim, correction: fix) == "It shipped in 2010 Then it grew.")
        #expect(applied(text, claim: claim, correction: fix) == "It shipped in 2010. Then it grew.")
    }

    @Test("A correction in mid-sentence takes no capital")
    func noCapitalMidSentence() {
        let text = "Analysts said the firm raised $5 million last year."
        let claim = "the firm raised $5 million", fix = "The firm raised $8 million."
        #expect(naive(text, claim: claim, correction: fix)
                == "Analysts said The firm raised $8 million. last year.")
        #expect(applied(text, claim: claim, correction: fix)
                == "Analysts said the firm raised $8 million last year.")
    }

    @Test("Words just before the claim are not doubled")
    func noDoubledLeadingWords() {
        let text = "Last year the company raised $5 million."
        let claim = "raised $5 million", fix = "the company raised $8 million"
        #expect(naive(text, claim: claim, correction: fix)
                == "Last year the company the company raised $8 million.")
        #expect(applied(text, claim: claim, correction: fix) == "Last year the company raised $8 million.")
    }

    @Test("Words just after the claim are not doubled")
    func noDoubledTrailingWords() {
        let text = "Prices rose 4% in May."
        let claim = "rose 4%", fix = "rose 3% in"
        #expect(naive(text, claim: claim, correction: fix) == "Prices rose 3% in in May.")
        #expect(applied(text, claim: claim, correction: fix) == "Prices rose 3% in May.")
    }

    @Test("The claim's own trailing space is kept")
    func keepsSpace() {
        let text = "In 2011 it shipped."
        let claim = "In 2011 ", fix = "In 2010"
        #expect(naive(text, claim: claim, correction: fix) == "In 2010it shipped.")
        #expect(applied(text, claim: claim, correction: fix) == "In 2010 it shipped.")
    }

    @Test("A repeated claim is corrected where the fact-checker found it")
    func rightOccurrence() {
        let text = "Revenue rose 5% in 2023. Costs fell. Revenue rose 5% in 2024."
        let second = (text as NSString).range(of: "Revenue rose 5% in 2024").location
        let claim = "Revenue rose 5%", fix = "Revenue rose 7%"
        #expect(naive(text, claim: claim, correction: fix)
                == "Revenue rose 7% in 2023. Costs fell. Revenue rose 5% in 2024.")
        #expect(applied(text, claim: claim, correction: fix, near: second)
                == "Revenue rose 5% in 2023. Costs fell. Revenue rose 7% in 2024.")
    }

    @Test("A claim quoted with straight quotes finds the draft's curly ones")
    func looseQuotes() {
        let text = "The CEO said \u{201C}we\u{2019}re profitable\u{201D} in March."
        let range = CorrectionSplice.locate("said \"we're profitable\"", in: text)
        #expect(range != nil)
        #expect(range.map { (text as NSString).substring(with: $0) } == "said \u{201C}we\u{2019}re profitable\u{201D}")
    }

    @Test("Only the changed words are replaced")
    func narrowEdit() throws {
        let text = "SQLite added WAL mode in 2011. It was fast."
        let range = try #require(CorrectionSplice.locate("SQLite added WAL mode in 2011", in: text))
        let edit = try #require(CorrectionSplice.edit(replacing: range, with: "SQLite added WAL mode in 2010.", in: text))
        #expect((text as NSString).substring(with: edit.range) == "2011")
        #expect(edit.replacement == "2010")
    }

    @Test("A correction the draft already has changes nothing")
    func noChange() throws {
        let text = "It shipped in 2010."
        let range = try #require(CorrectionSplice.locate("It shipped in 2010", in: text))
        #expect(CorrectionSplice.edit(replacing: range, with: "It shipped in 2010.", in: text) == nil)
    }
}
