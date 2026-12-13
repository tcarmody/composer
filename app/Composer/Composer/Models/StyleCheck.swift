import Foundation

/// A style check on a draft: The Batch style checker's findings, as the backend's
/// /drafts/{id}/style routes return them. See backend/services/style.py.

struct StyleFix: Decodable, Identifiable, Hashable {
    let id: String
    let before: String
    let after: String
    let why: String
    let guide: String
    let ruleId: String
    let location: String?
    let reverted: Bool

    enum CodingKeys: String, CodingKey {
        case id, before, after, why, guide, location, reverted
        case ruleId = "rule_id"
    }
}

struct StyleFlag: Decodable, Identifiable, Hashable {
    let id: String
    let passage: String
    let proposal: String
    let why: String
    let note: String?
    let guide: String
    let pass: String
    let location: String?
    let confidence: String?
    let status: String          // open | approved | edited | dismissed
    let resolution: String?
    let deletion: Bool
    let anchored: Bool
    let queryOnly: Bool
    let settledBy: Int?

    enum CodingKeys: String, CodingKey {
        case id, passage, proposal, why, note, guide, pass, location, confidence, status
        case resolution, deletion, anchored
        case queryOnly = "query_only"
        case settledBy = "settled_by"
    }

    var isOpen: Bool { status == "open" }
    var isTaken: Bool { status == "approved" || status == "edited" }
    var hasSuggestion: Bool { !proposal.isEmpty || deletion }
    /// A whole section rewritten to accord with the rest of a research summary.
    var isSectionRewrite: Bool { pass.hasPrefix("Rewrite") }
    /// The wording that goes in if this flag is taken.
    var wording: String {
        if status == "edited", let resolution { return resolution }
        return proposal
    }
}

struct StyleReading: Decodable, Hashable {
    let state: String           // running | done | failed
    let phase: String?
    let pending: [String]
    let done: [String]
    let error: String?

    var isRunning: Bool { state == "running" }
}

struct StyleDiscord: Decodable, Hashable {
    let section: String
    let with: [String]?
    let problem: String
    let needs: String?
}

struct StyleRewriting: Decodable, Hashable {
    let state: String           // idle | running | done | failed
    let phase: String?
    let error: String?
    let sections: Int
    let accord: [StyleDiscord]
    let accordAfter: [StyleDiscord]

    enum CodingKeys: String, CodingKey {
        case state, phase, error, sections, accord
        case accordAfter = "accord_after"
    }

    var isRunning: Bool { state == "running" }
}

struct StyleVerification: Decodable, Hashable {
    struct Discrepancy: Decodable, Hashable {
        let kind: String
        let detail: String
        let severity: String
    }
    let clean: Bool
    let discrepancies: [Discrepancy]

    var defects: [Discrepancy] { discrepancies.filter { $0.severity == "defect" } }
}

struct StyleGenre: Decodable, Hashable {
    let genre: String
    let confident: Bool?
    let conflict: String?

    var label: String { genre == "research summary" ? "research summary" : "news story" }
}

struct StylePlanSummary: Decodable, Hashable {
    let id: String?
    let label: String
}

struct StyleCheck: Decodable {
    let id: String
    let draftId: String
    let genre: StyleGenre
    let fixes: [StyleFix]
    let flags: [StyleFlag]
    let notes: [String]
    let passErrors: [String: String]
    var reading: StyleReading
    var rewriting: StyleRewriting
    let verification: StyleVerification?
    let plan: StylePlanSummary?
    let stale: Bool
    let applied: Bool
    var version: Int

    enum CodingKeys: String, CodingKey {
        case id, genre, fixes, flags, notes, reading, rewriting, verification, plan, stale
        case applied, version
        case draftId = "draft_id"
        case passErrors = "pass_errors"
    }

    var isWorking: Bool { reading.isRunning || rewriting.isRunning }
    var openFlags: Int { flags.filter(\.isOpen).count }
    var takenFlags: Int { flags.filter(\.isTaken).count }
    var activeFixes: Int { fixes.filter { !$0.reverted }.count }
}

/// What the stream reports between the full check at its start and at its end.
struct StyleProgress: Decodable {
    let reading: StyleReading
    let rewriting: StyleRewriting
    let version: Int
}

enum StyleStreamEvent {
    case started(StyleCheck)
    case progress(StyleProgress)
    case done(StyleCheck)

    static func parse(name: String, data: Data) -> StyleStreamEvent? {
        let decoder = JSONDecoder()
        switch name {
        case "started":
            return (try? decoder.decode(StyleCheck.self, from: data)).map { .started($0) }
        case "progress":
            return (try? decoder.decode(StyleProgress.self, from: data)).map { .progress($0) }
        case "done":
            return (try? decoder.decode(StyleCheck.self, from: data)).map { .done($0) }
        default:
            return nil
        }
    }
}

struct StylePlan: Decodable, Identifiable, Hashable {
    let id: String
    let label: String
    let available: Bool
    let whyNot: String

    enum CodingKeys: String, CodingKey {
        case id, label, available
        case whyNot = "why_not"
    }
}

struct StylePlansResponse: Decodable {
    struct Guide: Decodable {
        let name: String
        let bundled: Bool
        let entries: Int
    }
    let plans: [StylePlan]
    let defaultPlan: String
    let guide: Guide

    enum CodingKeys: String, CodingKey {
        case plans, guide
        case defaultPlan = "default"
    }
}

struct StyleNotApplied: Decodable, Hashable {
    let was: String
    let now: String
}

struct StyleApplyResponse: Decodable {
    let draft: Draft
    let notApplied: [StyleNotApplied]

    enum CodingKeys: String, CodingKey {
        case draft
        case notApplied = "not_applied"
    }
}

enum StyleFlagAction: String {
    case approve, dismiss, settle, edit, reopen, regenerate
}

extension APIError {
    /// The backend's own sentence for a refusal, rather than "HTTP 409: {\"detail\": …}".
    var styleMessage: String {
        if case .http(_, let body) = self,
           let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let detail = json["detail"] as? String {
            return detail
        }
        return errorDescription ?? "Request failed"
    }
}

/// GET /style/rules/stats: how each rule has fared, from the checker's dismissal record.
struct RuleStatsResponse: Decodable {
    struct Figures: Decodable, Equatable {
        let shown: Int
        let approved: Int
        let edited: Int
        let dismissed: Int
        let decided: Int
        /// Approved or edited, out of those decided; nil before any decision
        let acceptanceRate: Double?
        let dismissalRate: Double?

        enum CodingKeys: String, CodingKey {
            case shown, approved, edited, dismissed, decided
            case acceptanceRate = "acceptance_rate"
            case dismissalRate = "dismissal_rate"
        }
    }

    struct Rule: Decodable, Identifiable {
        let ruleId: String
        let guide: String
        let allTime: Figures
        let last30Days: Figures

        var id: String { ruleId }

        enum CodingKeys: String, CodingKey {
            case guide
            case ruleId = "rule_id"
            case allTime = "all_time"
            case last30Days = "last_30_days"
        }
    }

    let rules: [Rule]
    let threshold: Int
}
