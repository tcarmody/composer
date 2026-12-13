import Foundation
import Testing

@testable import Composer

// Real `verdict` and `done` payloads from POST /drafts/{id}/factcheck
// (backend/services/factcheck.py, stream_factcheck_sse), so a field renamed on the
// Python side fails here rather than as a fact-check panel with no library findings.

private let verdict = #"""
{"claim_id": "c0", "verdict": "supported", "explanation": "Release notes say July 2010.", "suggested_correction": null, "sources": [{"title": "Release history", "url": "https://sqlite.org/changes.html", "snippet": null, "kind": "web", "item_id": null}], "library": {"verdict": "contradicted", "explanation": "Your source says 2011.", "suggested_correction": "SQLite added WAL mode in 2011", "sources": [{"title": "SQLite: Write-Ahead Logging", "url": "https://sqlite.org/wal.html", "snippet": "WAL mode arrived in SQLite 3.7.0", "kind": "library", "item_id": "item-wal"}]}}
"""#

private let done = #"""
{"model_used": "claude-sonnet-5-5", "found_in_library": 8, "unchecked": ["Claim 7", "Claim 8"]}
"""#

private func json(_ s: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])
}

@Suite("Fact-check events")
struct FactCheckDecodingTests {
    @Test("A verdict carries web sources and the library's finding")
    func decodesVerdictWithLibrary() throws {
        let event = try #require(FactCheckStreamEvent.parse(name: "verdict", json: try json(verdict)))
        guard case .verdict(let id, let v, _, let correction, let sources, let library) = event else {
            Issue.record("not a verdict"); return
        }
        #expect(id == "c0")
        #expect(v == .supported)
        #expect(correction == nil)
        #expect(sources.count == 1)
        #expect(sources[0].isLibrary == false)
        let finding = try #require(library)
        #expect(finding.verdict == .contradicted)
        #expect(finding.suggestedCorrection == "SQLite added WAL mode in 2011")
        #expect(finding.sources.map(\.itemId) == ["item-wal"])
        #expect(finding.sources[0].isLibrary)
        #expect(finding.sources[0].snippet == "WAL mode arrived in SQLite 3.7.0")
    }

    @Test("A verdict without a library finding decodes as before")
    func decodesVerdictWithoutLibrary() throws {
        var payload = try json(verdict)
        payload["library"] = NSNull()
        let event = try #require(FactCheckStreamEvent.parse(name: "verdict", json: payload))
        guard case .verdict(_, _, _, _, _, let library) = event else { Issue.record("not a verdict"); return }
        #expect(library == nil)
    }

    @Test("A library source with no URL is kept; a web source with none is dropped")
    func sourcesNeedALinkOrAnItem() {
        #expect(FactCheckSource(json: ["title": "Notes", "url": "", "kind": "library", "item_id": "i1"]) != nil)
        #expect(FactCheckSource(json: ["title": "Page", "url": "", "kind": "web"]) == nil)
    }

    @Test("Done reports library coverage and unchecked claims")
    func decodesDone() throws {
        let event = try #require(FactCheckStreamEvent.parse(name: "done", json: try json(done)))
        guard case .done(let model, let found, let unchecked) = event else { Issue.record("not done"); return }
        #expect(model == "claude-sonnet-5-5")
        #expect(found == 8)
        #expect(unchecked == ["Claim 7", "Claim 8"])
    }
}
