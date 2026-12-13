import Foundation
import Testing

@testable import Composer

// Real replies from POST /drafts/{id}/assist (backend/services/assist_check.py), so a field
// renamed on the Python side fails here rather than as a missing warning in the sheet.

private let checked = #"""
{"suggestion":"Acme's Widget-3 scored 48 percent on the Zulu benchmark.","check":{"clean":false,"changes":[{"kind":"number","original":"47 percent","revised":"—","detail":"1 occurrence(s) of 47 percent present in the original, absent from the revision."},{"kind":"number","original":"—","revised":"48 percent","detail":"1 occurrence(s) of 48 percent appear in the revision but not the original."},{"kind":"proper name","original":"Zebra","revised":"—","detail":"Zebra appears 1 fewer time(s) in the revision."},{"kind":"proper name","original":"—","revised":"Zulu","detail":"Zulu appears 1 more time(s) in the revision."}]}}
"""#

@Suite("Assist fact checks")
struct AssistCheckDecodingTests {
    @Test("A reply with a check decodes")
    func decodesCheck() throws {
        let reply = try JSONDecoder().decode(DraftAssistResponse.self, from: Data(checked.utf8))
        let check = try #require(reply.check)
        #expect(check.clean == false)
        #expect(check.changes.count == 4)
        #expect(check.changes[0].summary == "Number dropped: 47 percent")
        #expect(check.changes[1].summary == "Number added: 48 percent")
        #expect(check.changes[3].summary == "Proper name added: Zulu")
    }

    @Test("A reply with no check, or from an older backend, decodes")
    func decodesWithoutCheck() throws {
        let none = #"{"suggestion": "x", "check": null}"#
        let old = #"{"suggestion": "x"}"#
        #expect(try JSONDecoder().decode(DraftAssistResponse.self, from: Data(none.utf8)).check == nil)
        #expect(try JSONDecoder().decode(DraftAssistResponse.self, from: Data(old.utf8)).check == nil)
    }

    @Test("A fact present on both sides reads as a change")
    func summaryForAChange() {
        let fact = AssistChangedFact(kind: "number", original: "47", revised: "48", detail: "")
        #expect(fact.summary == "Number: 47 → 48")
    }
}
