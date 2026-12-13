import Foundation
import Testing

@testable import Composer

// Real replies from GET /drafts/{id}/revisions and /revisions/{rev} (backend/routes/drafts.py),
// so a field renamed on the Python side fails here rather than as an empty History sheet.

private let list = #"""
{"revisions":[{"id":1,"origin":"assist","created_at":"2026-12-13 11:40:28","title":"GPT-6","word_count":2}]}
"""#

private let one = #"""
{"id":1,"origin":"assist","created_at":"2026-12-13 11:40:28","title":"GPT-6","word_count":2,"body":"First version."}
"""#

@Suite("Draft revisions")
struct DraftRevisionDecodingTests {
    @Test("The History list decodes")
    func decodesList() throws {
        let reply = try JSONDecoder().decode(DraftRevisionListResponse.self, from: Data(list.utf8))
        let revision = try #require(reply.revisions.first)
        #expect(revision.id == 1)
        #expect(revision.origin == .assist)
        #expect(revision.title == "GPT-6")
        #expect(revision.wordCount == 2)
        #expect(BackendDate.parse(revision.createdAt) != nil)
        #expect(revision.origin.replacedBy == "Replaced by an AI Assist suggestion")
    }

    @Test("One version decodes with its text")
    func decodesOne() throws {
        let revision = try JSONDecoder().decode(DraftRevision.self, from: Data(one.utf8))
        #expect(revision.body == "First version.")
        #expect(revision.origin == .assist)
    }

    @Test("An origin this app doesn't know still decodes")
    func decodesUnknownOrigin() throws {
        let newer = list.replacingOccurrences(of: #""assist""#, with: #""merge""#)
        let reply = try JSONDecoder().decode(DraftRevisionListResponse.self, from: Data(newer.utf8))
        #expect(reply.revisions.first?.origin == .other)
    }
}
