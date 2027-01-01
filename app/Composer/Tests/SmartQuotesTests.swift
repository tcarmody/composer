import Foundation
import Testing

@testable import Composer

@Suite("Smart quotes")
struct SmartQuotesTests {
    /// Types `text` one character at a time, as the editor's delegate sees it.
    private func typing(_ text: String) -> String {
        var out = ""
        for c in text {
            let line = out.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            out.append(SmartQuotes.typed(c, after: line) ?? c)
        }
        return out
    }

    @Test("A typed quotation opens and closes")
    func typedQuotation() {
        #expect(typing("She said \"no\" twice.") == "She said \u{201C}no\u{201D} twice.")
        #expect(typing("\"Yes,\" he said.") == "\u{201C}Yes,\u{201D} he said.")
        #expect(typing("(\"quoted\")") == "(\u{201C}quoted\u{201D})")
    }

    @Test("A typed apostrophe curls as a closing mark")
    func typedApostrophe() {
        #expect(typing("It won't ship; the models' scores.") == "It won\u{2019}t ship; the models\u{2019} scores.")
    }

    @Test("Single marks nest inside double ones")
    func typedNesting() {
        #expect(typing("\"'Yes,' she said,\" he wrote.")
                == "\u{201C}\u{2018}Yes,\u{2019} she said,\u{201D} he wrote.")
    }

    @Test("A quotation opens again on a new line")
    func typedNewLine() {
        #expect(typing("one\n\"two\"") == "one\n\u{201C}two\u{201D}")
    }

    @Test("Other characters are not the editor's to change")
    func typedOther() {
        #expect(SmartQuotes.typed("a", after: "") == nil)
        #expect(SmartQuotes.typed("\u{201C}", after: "") == nil)
    }

    @Test("Converting existing text leaves code alone")
    func convertLeavesCode() {
        #expect(SmartQuotes.convert("Run `print(\"hi\")` and \"see\".")
                == "Run `print(\"hi\")` and \u{201C}see\u{201D}.")
    }
}
