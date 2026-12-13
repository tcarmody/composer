import Foundation

/// Whether this backend can sign in to Google, whether it has, and as whom.
struct GoogleStatus: Decodable, Equatable {
    let configured: Bool
    let connected: Bool
    let account: String?
}

struct GoogleSignInResponse: Decodable {
    let url: String
}

/// The `detail` of a Google error from the backend: a `code` to react to, a message to
/// show, and for `google_doc_exists`, the Doc's link.
struct GoogleErrorDetail: Decodable, Equatable {
    let code: String
    let message: String
    let url: String?

    private struct Envelope: Decodable { let detail: GoogleErrorDetail }

    /// The detail inside an error from `APIClient`, if it is one of the backend's Google errors.
    static func from(_ error: Error) -> GoogleErrorDetail? {
        guard case APIError.http(_, let body) = error, let data = body.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Envelope.self, from: data).detail
    }
}

/// Send to Google Docs, for the draft being edited.
enum GoogleDocsPhase: Equatable {
    case idle
    case sending
    /// Google's consent page is open in the browser; the send continues once it's done
    case signingIn
    /// The draft was sent before: replace that Doc's text?
    case confirmReplace(url: String?)
    case error(String)
}
