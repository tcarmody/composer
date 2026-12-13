import Foundation
import Testing

@testable import Composer

// Replies shaped as backend/routes/drafts.py, routes/collections.py and the readiness route
// send them (see backend/tests/test_publication.py).

private func draft(_ publication: String) -> String {
    #"{"id": "cmp-draft-1", "title": "T", "body": "", "status": "wip", "created_at": "2026-12-13 12:00:00", "updated_at": "2026-12-13 12:00:00", "publication": \#(publication)}"#
}

private let collection = #"""
{"id": "cmp-coll-1", "name": "Issue 300", "description": null, "created_at": "2026-12-13 12:00:00", "member_count": 2, "default_publication": "the-batch"}
"""#

private let readiness = #"""
{"ready": false, "open": 0, "factcheck": {"status": "never"}, "style": {"status": "current", "open": 2, "running": false, "reason": "2 style flags still open."}, "issues": [], "gaps": ["Fact-check not run.", "2 style flags still open."]}
"""#

@Suite("Publications")
struct PublicationDecodingTests {
    @Test("A draft carries its publication, or none")
    func decodesDraftPublication() throws {
        let batch = try JSONDecoder().decode(Draft.self, from: Data(draft(#""the-batch""#).utf8))
        #expect(batch.publication == .theBatch)
        let none = try JSONDecoder().decode(Draft.self, from: Data(draft("null").utf8))
        #expect(none.publication == nil)
    }

    @Test("A publication this app doesn't know doesn't sink the draft")
    func toleratesUnknownPublication() throws {
        let d = try JSONDecoder().decode(Draft.self, from: Data(draft(#""the-rundown""#).utf8))
        #expect(d.publicationId == "the-rundown")
        #expect(d.publication == nil)
    }

    @Test("A collection carries the publication its drafts start with")
    func decodesCollectionPublication() throws {
        let c = try JSONDecoder().decode(Collection.self, from: Data(collection.utf8))
        #expect(c.defaultPublication == .theBatch)
    }

    @Test("Ready lists open style flags among its gaps")
    func decodesStyleInReadiness() throws {
        let r = try JSONDecoder().decode(Readiness.self, from: Data(readiness.utf8))
        #expect(r.gaps.contains("2 style flags still open."))
    }

    @Test("Every publication has the backend's id")
    func ids() {
        #expect(Publication.allCases.map(\.rawValue) == ["the-batch", "data-points", "andrews-letter", "other"])
    }
}
