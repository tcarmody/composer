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

struct Draft: Decodable, Identifiable, Hashable {
    let id: String
    let title: String?
    let body: String
    let status: DraftStatus
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, body, status
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct DraftListResponse: Decodable {
    let drafts: [Draft]
    let total: Int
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
