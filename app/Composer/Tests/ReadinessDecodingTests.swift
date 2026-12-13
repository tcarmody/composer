import Foundation
import Testing

@testable import Composer

// Real replies from GET /drafts/{id}/readiness (backend/services/readiness.py), so a field
// renamed on the Python side fails here rather than as an empty Ready panel.

private let checked = #"""
{"ready": false, "open": 1, "factcheck": {"status": "current", "checked_at": "2026-12-13 12:33:23", "claims_checked": 3, "found_in_library": 0, "unchecked": []}, "style": {"status": "no_publication", "open": 0, "reason": "Choose a publication for this draft to check its style."}, "issues": [{"id": "factcheck:c2", "check": "factcheck", "claim_id": "c2", "text": "The Moon is made of cheese", "offset": 20, "length": 26, "status": "checked", "verdict": "needs_context", "library_verdict": null, "reason": "Only in folklore.", "suggested_correction": null, "dismissed": true}, {"id": "factcheck:c0", "check": "factcheck", "claim_id": "c0", "text": "Water boils at 50 C at sea level", "offset": 48, "length": 32, "status": "checked", "verdict": "contradicted", "library_verdict": null, "reason": "It boils at 100 C.", "suggested_correction": "Water boils at 100 C at sea level", "dismissed": false}], "gaps": ["Choose a publication for this draft to check its style."]}
"""#

private let never = #"""
{"ready": false, "open": 0, "factcheck": {"status": "never"}, "style": {"status": "no_publication", "open": 0, "reason": "Choose a publication for this draft to check its style."}, "issues": [], "gaps": ["Fact-check not run.", "Choose a publication for this draft to check its style."]}
"""#

@Suite("Readiness")
struct ReadinessDecodingTests {
    @Test("A checked draft's open claims decode")
    func decodesChecked() throws {
        let r = try JSONDecoder().decode(Readiness.self, from: Data(checked.utf8))
        #expect(r.ready == false)
        #expect(r.open == 1)
        #expect(r.factcheck.status == .current)
        #expect(r.factcheck.claimsChecked == 3)
        #expect(r.issues.map(\.claimId) == ["c2", "c0"])
        #expect(r.issues[0].dismissed)
        #expect(r.issues[0].label == "Needs context")
        let water = r.issues[1]
        #expect(water.label == "Contradicted")
        #expect(water.offset == 48)
        #expect(water.suggestedCorrection == "Water boils at 100 C at sea level")
        #expect(r.gaps == ["Choose a publication for this draft to check its style."])
    }

    @Test("A draft never checked decodes with its gaps")
    func decodesNever() throws {
        let r = try JSONDecoder().decode(Readiness.self, from: Data(never.utf8))
        #expect(r.factcheck.status == .never)
        #expect(r.factcheck.checkedAt == nil)
        #expect(r.issues.isEmpty)
        #expect(r.gaps.first == "Fact-check not run.")
    }
}
