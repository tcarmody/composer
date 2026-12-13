import Foundation
import Testing

@testable import Composer

// A real reply from GET /style/rules/stats (backend/services/style.py, rule_stats), so a field
// renamed on either side of the checker fails here rather than as an empty Style settings tab.

private let stats = #"""
{"rules": [{"rule_id": "diction", "guide": "VIOLENCE", "all_time": {"shown": 1, "approved": 0, "edited": 0, "dismissed": 1, "decided": 1, "acceptance_rate": 0.0, "dismissal_rate": 1.0}, "last_30_days": {"shown": 1, "approved": 0, "edited": 0, "dismissed": 1, "decided": 1, "acceptance_rate": 0.0, "dismissal_rate": 1.0}}, {"rule_id": "new-for-recent", "guide": "Vocabulary — New", "all_time": {"shown": 1, "approved": 0, "edited": 0, "dismissed": 0, "decided": 0, "acceptance_rate": null, "dismissal_rate": null}, "last_30_days": {"shown": 1, "approved": 0, "edited": 0, "dismissed": 0, "decided": 0, "acceptance_rate": null, "dismissal_rate": null}}], "threshold": 3}
"""#

@Suite("Style rule stats")
struct RuleStatsDecodingTests {
    @Test("Each rule's figures decode, with no rate before a decision")
    func decodes() throws {
        let r = try JSONDecoder().decode(RuleStatsResponse.self, from: Data(stats.utf8))
        #expect(r.threshold == 3)
        #expect(r.rules.map(\.ruleId) == ["diction", "new-for-recent"])
        let diction = r.rules[0]
        #expect(diction.guide == "VIOLENCE")
        #expect(diction.allTime.dismissed == 1)
        #expect(diction.allTime.acceptanceRate == 0.0)
        #expect(diction.last30Days.shown == 1)
        #expect(r.rules[1].allTime.acceptanceRate == nil)
        #expect(r.rules[1].guide == "Vocabulary \u{2014} New")
    }
}
