import Foundation
import Testing

@testable import Composer

// Replies shaped as backend/routes/drafts.py and routes/google.py send them (see
// backend/tests/test_google_docs.py), so a renamed field fails here rather than as a
// send that never offers to replace.

private let sentDraft = #"""
{"id": "cmp-draft-1", "title": "Issue 300", "body": "# Issue 300", "status": "wip", "created_at": "2026-12-13 12:00:00", "updated_at": "2026-12-13 12:00:00", "google_doc_id": "doc-2", "google_doc_url": "https://docs.google.com/document/d/doc-2/edit"}
"""#

private let olderDraft = #"""
{"id": "cmp-draft-1", "title": null, "body": "", "status": "final", "created_at": "2026-12-13 12:00:00", "updated_at": "2026-12-13 12:00:00"}
"""#

private let exists = #"""
{"detail": {"code": "google_doc_exists", "message": "This draft is already in Google Docs. Replace that Doc's text?", "url": "https://docs.google.com/document/d/doc-2/edit"}}
"""#

private let signInNeeded = #"""
{"detail": {"code": "google_sign_in_needed", "message": "Sign in to Google first."}}
"""#

@Suite("Google Docs")
struct GoogleDocsDecodingTests {
    @Test("A sent draft carries its Doc")
    func decodesSentDraft() throws {
        let d = try JSONDecoder().decode(Draft.self, from: Data(sentDraft.utf8))
        #expect(d.googleDocId == "doc-2")
        #expect(d.googleDocUrl == "https://docs.google.com/document/d/doc-2/edit")
    }

    @Test("A draft from a backend without the fields still decodes")
    func decodesOlderDraft() throws {
        let d = try JSONDecoder().decode(Draft.self, from: Data(olderDraft.utf8))
        #expect(d.googleDocId == nil)
        #expect(d.status == .final)
    }

    @Test("The 409s become details the send can act on")
    func readsErrorDetails() {
        let e = GoogleErrorDetail.from(APIError.http(status: 409, body: exists))
        #expect(e?.code == "google_doc_exists")
        #expect(e?.url == "https://docs.google.com/document/d/doc-2/edit")
        #expect(GoogleErrorDetail.from(APIError.http(status: 409, body: signInNeeded))?.code == "google_sign_in_needed")
        #expect(GoogleErrorDetail.from(APIError.http(status: 500, body: "Internal Server Error")) == nil)
    }

    @Test("Status decodes, signed out or in")
    func decodesStatus() throws {
        let out = try JSONDecoder().decode(GoogleStatus.self, from: Data(#"{"configured": true, "connected": false, "account": null}"#.utf8))
        #expect(out == GoogleStatus(configured: true, connected: false, account: nil))
    }
}
