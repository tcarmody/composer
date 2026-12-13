import Foundation

enum DraftStatus: String, Codable, Hashable, CaseIterable {
    case wip
    case final

    var label: String {
        switch self {
        case .wip: return "Draft"
        case .final: return "Final"
        }
    }
}

/// The publication a draft is for, which chooses its style checks (backend/schemas.py).
/// Other has no house style, so no style checks.
enum Publication: String, Codable, Hashable, CaseIterable {
    case theBatch = "the-batch"
    case dataPoints = "data-points"
    case andrewsLetter = "andrews-letter"
    case other

    var label: String {
        switch self {
        case .theBatch: return "The Batch"
        case .dataPoints: return "Data Points"
        case .andrewsLetter: return "Andrew's letter"
        case .other: return "Other"
        }
    }
}

struct Draft: Decodable, Identifiable, Hashable {
    let id: String
    let title: String?
    let body: String
    let status: DraftStatus
    let createdAt: String
    let updatedAt: String
    /// The Google Doc this draft was last sent to (Send to Google Docs)
    var googleDocId: String? = nil
    var googleDocUrl: String? = nil
    /// None until the writer chooses one; a draft compiled from a collection starts with its.
    /// Kept as sent, so a publication a newer backend adds doesn't sink the whole draft.
    var publicationId: String? = nil
    var publication: Publication? { publicationId.flatMap(Publication.init(rawValue:)) }

    enum CodingKeys: String, CodingKey {
        case id, title, body, status
        case publicationId = "publication"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case googleDocId = "google_doc_id"
        case googleDocUrl = "google_doc_url"
    }
}

struct DraftListResponse: Decodable {
    let drafts: [Draft]
    let total: Int
}

/// What made a change to a draft's body. A revision is the version a change replaced, so its
/// origin says what replaced it. See backend/repositories/drafts.py.
enum DraftChangeOrigin: String, Codable, Hashable {
    case edit, style, factcheck, assist, append, restore, sync
    /// Anything a newer backend adds, so an unknown origin doesn't sink the whole list
    case other

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DraftChangeOrigin(rawValue: raw) ?? .other
    }

    /// "Replaced by …", for the History list
    var replacedBy: String {
        switch self {
        case .edit: return "Replaced by your edits"
        case .style: return "Replaced by style changes"
        case .factcheck: return "Replaced by a fact-check correction"
        case .assist: return "Replaced by an AI Assist suggestion"
        case .append: return "Replaced when text was added"
        case .restore: return "Replaced by a restore"
        case .sync: return "Replaced by a sync"
        case .other: return "Replaced"
        }
    }
}

/// One earlier version of a draft, without its text.
struct DraftRevisionSummary: Decodable, Identifiable, Hashable {
    let id: Int
    let origin: DraftChangeOrigin
    let createdAt: String
    let title: String?
    let wordCount: Int

    enum CodingKeys: String, CodingKey {
        case id, origin, title
        case createdAt = "created_at"
        case wordCount = "word_count"
    }
}

struct DraftRevisionListResponse: Decodable {
    let revisions: [DraftRevisionSummary]
}

/// One earlier version of a draft, with its text.
struct DraftRevision: Decodable, Identifiable, Hashable {
    let id: Int
    let origin: DraftChangeOrigin
    let createdAt: String
    let title: String?
    let body: String

    enum CodingKeys: String, CodingKey {
        case id, origin, title, body
        case createdAt = "created_at"
    }
}

enum DraftAssistAction: String, Codable, CaseIterable {
    case rewrite
    case expand
    case summarize
    case tighten
    case audio

    var label: String {
        switch self {
        case .rewrite: return "Rewrite"
        case .expand: return "Expand"
        case .summarize: return "Summarize"
        case .tighten: return "Tighten"
        case .audio: return "Audio"
        }
    }

    var description: String {
        switch self {
        case .rewrite: return "Rewrite for clarity and directness"
        case .expand: return "Expand with more detail and examples"
        case .summarize: return "Summarize in one tight paragraph"
        case .tighten: return "Cut hedging and filler"
        case .audio: return "Rewrite as a script to be read aloud"
        }
    }
}

struct DraftAssistResponse: Decodable {
    let suggestion: String
    /// The facts the suggestion changed; nil when the backend couldn't check (or is older)
    let check: AssistCheck?
}

/// What an Assist suggestion changed of the passage's numbers, names, quotations and links:
/// the style tool's Pass 7, filtered for the action (a summary may drop facts, an audio
/// script rounds its figures). It reads no style guide, so it applies to every draft.
struct AssistCheck: Decodable, Equatable {
    let clean: Bool
    let changes: [AssistChangedFact]
}

struct AssistChangedFact: Decodable, Equatable, Hashable {
    /// number, quotation, link, model name, or proper name
    let kind: String
    /// "—" when the suggestion added it
    let original: String
    /// "—" when the suggestion dropped it
    let revised: String
    let detail: String

    /// One line for the sheet, e.g. "Number: 47 percent → 48 percent"
    var summary: String {
        let label = kind.prefix(1).uppercased() + kind.dropFirst()
        switch (original == "—", revised == "—") {
        case (true, false): return "\(label) added: \(revised)"
        case (false, true): return "\(label) dropped: \(original)"
        default: return "\(label): \(original) → \(revised)"
        }
    }
}

struct DraftSource: Decodable, Identifiable, Hashable {
    let id: Int
    let draftId: String
    let itemId: String
    let excerpt: String?
    let addedAt: String
    let itemTitle: String?
    let itemAuthor: String?
    let itemUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, excerpt
        case draftId = "draft_id"
        case itemId = "item_id"
        case addedAt = "added_at"
        case itemTitle = "item_title"
        case itemAuthor = "item_author"
        case itemUrl = "item_url"
    }
}

struct DraftSourceListResponse: Decodable {
    let sources: [DraftSource]
}
