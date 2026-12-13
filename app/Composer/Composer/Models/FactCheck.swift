import Foundation

enum FactCheckVerdict: String {
    case supported
    case contradicted
    case unverified
    case needsContext = "needs_context"

    var label: String {
        switch self {
        case .supported: return "Supported"
        case .contradicted: return "Contradicted"
        case .unverified: return "Unverified"
        case .needsContext: return "Needs context"
        }
    }

    var symbol: String {
        switch self {
        case .supported: return "checkmark.circle.fill"
        case .contradicted: return "xmark.octagon.fill"
        case .unverified: return "questionmark.circle"
        case .needsContext: return "exclamationmark.triangle.fill"
        }
    }
}

struct FactCheckSource: Identifiable, Hashable {
    let title: String
    let url: String
    let snippet: String?
    /// Set for a passage from an item in the writer's library; nil for a web source.
    let itemId: String?

    var isLibrary: Bool { itemId != nil }
    var id: String { itemId ?? url }

    init?(json: [String: Any]) {
        let url = (json["url"] as? String) ?? ""
        let itemId = (json["kind"] as? String) == "library"
            ? (json["item_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            : nil
        // A web source needs a link; a library source needs its item
        guard itemId != nil || !url.isEmpty else { return nil }
        self.url = url
        self.itemId = itemId
        self.title = (json["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
        self.snippet = (json["snippet"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// What the writer's library says about a claim, shown with the web verdict.
struct FactCheckLibraryFinding: Hashable {
    let verdict: FactCheckVerdict
    let explanation: String
    let suggestedCorrection: String?
    let sources: [FactCheckSource]

    init?(json: [String: Any]?) {
        guard let json,
              let raw = json["verdict"] as? String,
              let verdict = FactCheckVerdict(rawValue: raw) else { return nil }
        self.verdict = verdict
        self.explanation = (json["explanation"] as? String) ?? ""
        self.suggestedCorrection = (json["suggested_correction"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.sources = ((json["sources"] as? [[String: Any]]) ?? []).compactMap(FactCheckSource.init(json:))
    }
}

struct FactCheckExtractedClaim: Identifiable, Hashable {
    let id: String
    let claim: String
    let kind: String?
    let offset: Int?
    let length: Int?

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String,
              let claim = json["claim"] as? String,
              !claim.isEmpty else { return nil }
        self.id = id
        self.claim = claim
        self.kind = json["kind"] as? String
        self.offset = json["offset"] as? Int
        self.length = json["length"] as? Int
    }
}

enum FactCheckStreamEvent {
    case extracted([FactCheckExtractedClaim])
    case verdict(
        claimId: String,
        verdict: FactCheckVerdict,
        explanation: String,
        suggestedCorrection: String?,
        sources: [FactCheckSource],
        library: FactCheckLibraryFinding?
    )
    /// `foundInLibrary`: claims the library bore on. `unchecked`: claims past the cap,
    /// most important first, that weren't checked.
    case done(modelUsed: String, foundInLibrary: Int, unchecked: [String])
    case error(message: String, claimId: String?)

    static func parse(name: String, json: [String: Any]) -> FactCheckStreamEvent? {
        switch name {
        case "extracted":
            let arr = (json["claims"] as? [[String: Any]]) ?? []
            return .extracted(arr.compactMap(FactCheckExtractedClaim.init(json:)))
        case "verdict":
            guard let claimId = json["claim_id"] as? String,
                  let verdictRaw = json["verdict"] as? String,
                  let verdict = FactCheckVerdict(rawValue: verdictRaw) else {
                return nil
            }
            let explanation = (json["explanation"] as? String) ?? ""
            let correction = (json["suggested_correction"] as? String).flatMap {
                $0.isEmpty ? nil : $0
            }
            let sources = ((json["sources"] as? [[String: Any]]) ?? [])
                .compactMap(FactCheckSource.init(json:))
            return .verdict(
                claimId: claimId,
                verdict: verdict,
                explanation: explanation,
                suggestedCorrection: correction,
                sources: sources,
                library: FactCheckLibraryFinding(json: json["library"] as? [String: Any])
            )
        case "done":
            return .done(
                modelUsed: (json["model_used"] as? String) ?? "",
                foundInLibrary: (json["found_in_library"] as? Int) ?? 0,
                unchecked: (json["unchecked"] as? [String]) ?? []
            )
        case "error":
            return .error(
                message: (json["message"] as? String) ?? "Unknown error",
                claimId: json["claim_id"] as? String
            )
        default:
            return nil
        }
    }
}

struct FactCheckClaimState: Identifiable {
    enum Status {
        case pending
        case verified
        case failed(String)
    }

    let id: String
    let claim: String
    let kind: String?
    /// Where the claim sits in the editor's text, roughly: the fact-checker's offset in the passage
    /// it read, plus where that passage began. Used to pick the right occurrence of a repeated quote.
    var offset: Int? = nil
    var status: Status
    var verdict: FactCheckVerdict?
    var explanation: String = ""
    var suggestedCorrection: String?
    var sources: [FactCheckSource] = []
    var library: FactCheckLibraryFinding?
    var applied: Bool = false
}
