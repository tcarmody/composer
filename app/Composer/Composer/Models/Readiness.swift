import Foundation

/// What's still open in a draft before it's published: GET /drafts/{id}/readiness
/// (backend/services/readiness.py). The fact-check's open claims in draft order, and what
/// wasn't checked. The app adds its proofreader's findings to these on its side.
struct Readiness: Decodable, Equatable {
    struct FactCheck: Decodable, Equatable {
        enum Status: String, Decodable { case never, current, stale }
        let status: Status
        let checkedAt: String?
        let claimsChecked: Int?
        let foundInLibrary: Int?
        let unchecked: [String]?

        enum CodingKeys: String, CodingKey {
            case status, unchecked
            case checkedAt = "checked_at"
            case claimsChecked = "claims_checked"
            case foundInLibrary = "found_in_library"
        }
    }

    /// The fact-check is current and nothing it found is still open
    let ready: Bool
    let open: Int
    let factcheck: FactCheck
    let issues: [ReadinessIssue]
    /// What wasn't checked, in plain words
    let gaps: [String]
}

/// An open claim from the last whole-draft fact-check.
struct ReadinessIssue: Decodable, Identifiable, Equatable {
    let id: String
    let claimId: String
    let text: String
    /// Where the claim was in the Markdown body when it was checked
    let offset: Int?
    let length: Int?
    let status: String
    let verdict: String?
    let libraryVerdict: String?
    let reason: String
    let suggestedCorrection: String?
    let dismissed: Bool

    enum CodingKeys: String, CodingKey {
        case id, text, offset, length, status, verdict, reason, dismissed
        case claimId = "claim_id"
        case libraryVerdict = "library_verdict"
        case suggestedCorrection = "suggested_correction"
    }

    var failed: Bool { status == "failed" }

    /// What's wrong, in a word or two
    var label: String {
        if failed { return "Not checked" }
        if let v = verdict.flatMap(FactCheckVerdict.init(rawValue:)), v != .supported { return v.label }
        return "Your library disagrees"
    }
}

enum ReadinessStreamEvent {
    case extracted(count: Int)
    case checked
    case readiness(Readiness)
    case error(String)
}
