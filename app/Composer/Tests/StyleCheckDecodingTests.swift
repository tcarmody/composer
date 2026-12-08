import Foundation
import Testing

@testable import Composer

// The fixture is a real reply from the backend's /drafts/{id}/style route (captured from
// backend/services/style.py's payload), so a field renamed on the Python side fails here
// rather than as an empty panel.

private let reply = #"""
{"id": "9907ddb45013", "draft_id": "draft-1", "genre": {"genre": "news", "confident": true, "evidence": {"key_insight_section": false}, "conflict": null}, "fixes": [{"id": "d99dcc478a", "start": 17, "end": 31, "before": "newly-released", "after": "newly released", "rule_id": "ly-adverb-hyphen", "guide": "HYPHENS", "why": "Adverbs ending in ly almost never take a hyphen.", "pass": "Pass 0 — deterministic scan", "location": "What's new", "reverted": false}, {"id": "797d2438d6", "start": 50, "end": 54, "before": "U.S.", "after": "US", "rule_id": "us-periods", "guide": "Vocabulary — United States", "why": "US takes no periods.", "pass": "Pass 0 — deterministic scan", "location": "What's new", "reverted": true}], "flags": [{"id": "a0c623c2b6", "passage": "The newly-released model scored 95%, U.S.", "rule_id": "new-for-recent", "guide": "Vocabulary — New", "why": "The word \"new\" goes stale.", "proposal": "", "pass": "Pass 0 — deterministic scan", "start": 13, "end": 54, "location": "What's new", "confidence": "high", "note": "", "status": "open", "resolution": null, "deletion": false, "settled_by": 0, "anchored": true, "query_only": false, "gate": null, "standing": "", "overlap": null}, {"id": "a148fb9dc6", "passage": "costs less", "rule_id": "x", "guide": "CLARITY", "why": "Say how much.", "proposal": "costs half as much", "pass": "Pass 3 — sentences", "start": 78, "end": 88, "location": "", "confidence": "medium", "note": "", "status": "edited", "resolution": "costs a third as much", "deletion": false, "settled_by": 0, "anchored": true, "query_only": false, "gate": null, "standing": "", "overlap": null}], "notes": [], "pass_errors": {}, "reading": {"state": "done", "phase": "", "pending": [], "done": [], "error": ""}, "rewriting": {"state": "idle", "phase": "", "error": "", "sections": 0, "accord": [], "accord_after": []}, "verification": {"clean": true, "counts": {"numbers": 1}, "discrepancies": []}, "plan": null, "stale": false, "applied": false, "version": 3, "markdown_spans": {"d99dcc478a": [19, 33]}}
"""#

@Suite("Style check replies")
struct StyleCheckDecodingTests {
    private func decoded() throws -> StyleCheck {
        try JSONDecoder().decode(StyleCheck.self, from: Data(reply.utf8))
    }

    @Test("A real reply decodes")
    func decodes() throws {
        let check = try decoded()
        #expect(check.draftId == "draft-1")
        #expect(check.genre.label == "news story")
        #expect(check.fixes.count == 2)
        #expect(check.flags.count == 2)
        #expect(check.verification?.clean == true)
        #expect(check.plan == nil)
    }

    @Test("Counts leave out undone fixes and decided flags")
    func counts() throws {
        let check = try decoded()
        #expect(check.activeFixes == 1)
        #expect(check.openFlags == 1)
        #expect(check.takenFlags == 1)
        #expect(!check.isWorking)
    }

    @Test("An edited flag's wording is the writer's own")
    func wording() throws {
        let flag = try decoded().flags[1]
        #expect(flag.isTaken)
        #expect(flag.wording == "costs a third as much")
        #expect(flag.hasSuggestion)
    }

    @Test("A flag with no proposal has nothing to accept")
    func noSuggestion() throws {
        let flag = try decoded().flags[0]
        #expect(!flag.hasSuggestion)
        #expect(flag.isOpen)
    }

    @Test("Progress events update the reading state")
    func progress() throws {
        let json = #"{"reading": {"state": "running", "phase": "reading", "pending": ["Pass 3 — sentences"], "done": ["Pass 1 — structure"], "error": ""}, "rewriting": {"state": "idle", "phase": "", "error": "", "sections": 0, "accord": [], "accord_after": []}, "version": 7}"#
        guard case .progress(let p) = StyleStreamEvent.parse(name: "progress", data: Data(json.utf8)) else {
            Issue.record("progress did not parse")
            return
        }
        #expect(p.reading.isRunning)
        #expect(p.reading.pending.count == 1)
        #expect(p.version == 7)
        #expect(StyleStreamEvent.parse(name: "unknown", data: Data("{}".utf8)) == nil)
    }

    @Test("A refusal reads as the backend's own sentence")
    func refusalMessage() {
        let error = APIError.http(status: 409, body: #"{"detail": "The draft has changed since it was checked."}"#)
        #expect(error.styleMessage == "The draft has changed since it was checked.")
        #expect(APIError.http(status: 500, body: "oops").styleMessage.hasPrefix("HTTP 500"))
    }
}
