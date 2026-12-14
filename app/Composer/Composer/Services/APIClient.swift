import Foundation

struct HealthResponse: Decodable {
    let status: String
    let version: String
    let schemaVersion: Int
    let authEnabled: Bool
    let ingestAuthEnabled: Bool
    let commit: String?

    enum CodingKeys: String, CodingKey {
        case status
        case version
        case commit
        case schemaVersion = "schema_version"
        case authEnabled = "auth_enabled"
        case ingestAuthEnabled = "ingest_auth_enabled"
    }
}

enum APIError: LocalizedError {
    case invalidURL
    case http(status: Int, body: String)
    case decoding(Error)
    case transport(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid URL"
        case .http(let status, let body):
            return "HTTP \(status): \(body.prefix(200))"
        case .decoding(let err):
            return "Decoding error: \(err.localizedDescription)"
        case .transport(let err):
            return err.localizedDescription
        }
    }
}

final class APIClient {
    /// Default backend: the local supervised instance (zero-latency,
    /// works offline). Its sync worker relays writes to the cloud replica.
    static let localBaseURLString = "http://127.0.0.1:5006"
    /// Cloud replica on Railway — reachable by entering it in Settings.
    static let cloudBaseURLString = "https://composer.up.railway.app"
    /// UserDefaults key persisting the user-chosen backend URL.
    static let baseURLDefaultsKey = "COMPOSER_BASE_URL"

    /// Resolves the configured base URL: persisted value, else local default.
    static func resolveBaseURL() -> URL {
        if let stored = UserDefaults.standard.string(forKey: baseURLDefaultsKey),
           !stored.isEmpty, let url = URL(string: stored), url.host != nil {
            return url
        }
        return URL(string: localBaseURLString)!
    }

    var baseURL: URL
    var apiKey: String?
    private let session: URLSession

    /// True when the backend is not on this machine — i.e. we shouldn't try to
    /// supervise a local Python process.
    var isRemote: Bool {
        guard let host = baseURL.host else { return true }
        return !(host == "127.0.0.1" || host == "localhost" || host == "::1")
    }

    init(
        baseURL: URL? = nil,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL ?? APIClient.resolveBaseURL()
        self.session = session
    }

    // MARK: - Health

    func health() async throws -> HealthResponse {
        try await request("/v1/health", auth: false)
    }

    // MARK: - Items

    func listItems(
        query: String? = nil,
        archived: Bool? = false,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> ItemListResponse {
        var qs: [String] = []
        if let query, !query.isEmpty {
            qs.append("q=\(urlEncode(query))")
        }
        if let archived {
            qs.append("archived=\(archived)")
        }
        if let limit { qs.append("limit=\(limit)") }
        if let offset { qs.append("offset=\(offset)") }
        let path = "/items" + (qs.isEmpty ? "" : "?\(qs.joined(separator: "&"))")
        return try await request(path)
    }

    func getItem(id: String) async throws -> Item {
        try await request("/items/\(id)")
    }

    func setItemArchived(id: String, archived: Bool) async throws -> Item {
        let body = try JSONSerialization.data(withJSONObject: ["archived": archived])
        return try await request("/items/\(id)", method: "PATCH", body: body)
    }

    func deleteItem(id: String) async throws {
        let _: EmptyResponse = try await request("/items/\(id)", method: "DELETE", allow204: true)
    }

    func refreshItem(id: String) async throws -> Item {
        let body = try JSONSerialization.data(withJSONObject: [String: Any]())
        return try await request("/items/\(id)/refresh", method: "POST", body: body)
    }

    func fetchItemContent(id: String) async throws -> Item {
        let body = try JSONSerialization.data(withJSONObject: [String: Any]())
        return try await request("/items/\(id)/fetch-content", method: "POST", body: body)
    }

    func summarizeItem(id: String) async throws -> Item {
        let body = try JSONSerialization.data(withJSONObject: [String: Any]())
        return try await request("/items/\(id)/summarize", method: "POST", body: body)
    }

    // MARK: - LLM keys

    func getLLMKeys() async throws -> [String: LLMKeyStatus] {
        let resp: LLMKeysStatusResponse = try await request("/v1/settings/llm-keys")
        return resp.keys
    }

    func setLLMKey(_ name: String, value: String) async throws -> [String: LLMKeyStatus] {
        let payload: [String: Any] = [name: value]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let resp: LLMKeysStatusResponse = try await request(
            "/v1/settings/llm-keys", method: "PUT", body: body
        )
        return resp.keys
    }

    func clearLLMKey(_ name: String) async throws -> [String: LLMKeyStatus] {
        let resp: LLMKeysStatusResponse = try await request(
            "/v1/settings/llm-keys/\(name)", method: "DELETE"
        )
        return resp.keys
    }

    // MARK: - Notes

    func listNotes(limit: Int = 100, offset: Int = 0) async throws -> NoteListResponse {
        try await request("/notes?limit=\(limit)&offset=\(offset)")
    }

    func getNote(id: String) async throws -> Note {
        try await request("/notes/\(id)")
    }

    func createNote(title: String? = nil, body: String = "") async throws -> Note {
        var payload: [String: Any] = ["body": body]
        if let title { payload["title"] = title }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/notes", method: "POST", body: data)
    }

    func patchNote(id: String, title: String?? = nil, body: String? = nil) async throws -> Note {
        var payload: [String: Any] = [:]
        if case .some(let value) = title {
            payload["title"] = value ?? NSNull()
        }
        if let body { payload["body"] = body }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/notes/\(id)", method: "PATCH", body: data)
    }

    func deleteNote(id: String) async throws {
        let _: EmptyResponse = try await request("/notes/\(id)", method: "DELETE", allow204: true)
    }

    // MARK: - Drafts

    func listDrafts(limit: Int = 100, offset: Int = 0) async throws -> DraftListResponse {
        try await request("/drafts?limit=\(limit)&offset=\(offset)")
    }

    func getDraft(id: String) async throws -> Draft {
        try await request("/drafts/\(id)")
    }

    func createDraft(
        title: String? = nil,
        body: String = "",
        status: DraftStatus = .wip
    ) async throws -> Draft {
        var payload: [String: Any] = ["body": body, "status": status.rawValue]
        if let title { payload["title"] = title }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/drafts", method: "POST", body: data)
    }

    /// `origin` labels the version a body change replaces: `.assist` or `.factcheck` when the
    /// writer accepted one, else `.edit`.
    func patchDraft(
        id: String,
        title: String?? = nil,
        body: String? = nil,
        status: DraftStatus? = nil,
        origin: DraftChangeOrigin = .edit,
        publication: Publication? = nil
    ) async throws -> Draft {
        var payload: [String: Any] = [:]
        if let publication { payload["publication"] = publication.rawValue }
        if case .some(let value) = title {
            payload["title"] = value ?? NSNull()
        }
        if let body { payload["body"] = body }
        if let status { payload["status"] = status.rawValue }
        if origin != .edit { payload["origin"] = origin.rawValue }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/drafts/\(id)", method: "PATCH", body: data)
    }

    // MARK: - Google Docs

    func googleStatus() async throws -> GoogleStatus {
        try await request("/google/status")
    }

    /// Starts Google sign-in; returns the consent page to open in the browser.
    func googleSignIn() async throws -> URL {
        let response: GoogleSignInResponse = try await request("/google/sign-in", method: "POST")
        guard let url = URL(string: response.url) else { throw APIError.invalidURL }
        return url
    }

    func googleSignOut() async throws -> GoogleStatus {
        try await request("/google/sign-out", method: "POST")
    }

    /// Sends the saved draft to Google Docs. A draft sent before answers 409
    /// `google_doc_exists` unless `replace` is true.
    func sendDraftToGoogleDocs(id: String, replace: Bool) async throws -> Draft {
        let body = try JSONSerialization.data(withJSONObject: ["replace": replace])
        return try await request("/drafts/\(id)/google-doc", method: "POST", body: body)
    }

    func deleteDraft(id: String) async throws {
        let _: EmptyResponse = try await request("/drafts/\(id)", method: "DELETE", allow204: true)
    }

    func appendToDraft(
        id: String,
        text: String,
        sourceItemId: String? = nil,
        excerpt: String? = nil
    ) async throws -> Draft {
        var payload: [String: Any] = ["text": text]
        if let sourceItemId { payload["item_id"] = sourceItemId }
        if let excerpt { payload["excerpt"] = excerpt }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/drafts/\(id)/append", method: "POST", body: data)
    }

    func listDraftRevisions(id: String) async throws -> DraftRevisionListResponse {
        try await request("/drafts/\(id)/revisions")
    }

    func getDraftRevision(draftId: String, revisionId: Int) async throws -> DraftRevision {
        try await request("/drafts/\(draftId)/revisions/\(revisionId)")
    }

    /// Put an earlier version back; the version it replaces becomes a revision itself.
    func restoreDraftRevision(draftId: String, revisionId: Int) async throws -> Draft {
        try await request("/drafts/\(draftId)/revisions/\(revisionId)/restore", method: "POST")
    }

    func listDraftSources(id: String) async throws -> DraftSourceListResponse {
        try await request("/drafts/\(id)/sources")
    }

    /// Adds the library article at `url` to the draft's Sources, once; answers with
    /// the draft's sources.
    func addDraftSource(draftId: String, url: String, excerpt: String) async throws -> DraftSourceListResponse {
        let body = try JSONSerialization.data(withJSONObject: ["url": url, "excerpt": excerpt])
        return try await request("/drafts/\(draftId)/sources", method: "POST", body: body)
    }

    func deleteDraftSource(draftId: String, sourceId: Int) async throws {
        let _: EmptyResponse = try await request(
            "/drafts/\(draftId)/sources/\(sourceId)",
            method: "DELETE",
            allow204: true
        )
    }

    func assistDraft(
        id: String,
        action: DraftAssistAction,
        selection: String? = nil,
        instructions: String? = nil
    ) async throws -> DraftAssistResponse {
        var payload: [String: Any] = ["action": action.rawValue]
        if let selection, !selection.isEmpty { payload["selection"] = selection }
        if let instructions, !instructions.isEmpty {
            payload["instructions"] = instructions
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/drafts/\(id)/assist", method: "POST", body: data)
    }

    // MARK: - Collections

    func listCollections() async throws -> [Collection] {
        try await request("/collections")
    }

    func createCollection(name: String, description: String? = nil) async throws -> Collection {
        var body: [String: Any] = ["name": name]
        if let description { body["description"] = description }
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await request("/collections", method: "POST", body: data)
    }

    /// The publication drafts compiled from the collection start with
    func setCollectionPublication(id: String, publication: Publication) async throws -> Collection {
        let data = try JSONSerialization.data(withJSONObject: ["default_publication": publication.rawValue])
        return try await request("/collections/\(id)", method: "PATCH", body: data)
    }

    func getCollection(id: String) async throws -> Outline {
        try await request("/collections/\(id)")
    }

    func deleteCollection(id: String) async throws {
        let _: EmptyResponse = try await request("/collections/\(id)", method: "DELETE", allow204: true)
    }

    func addCollectionMember(id: String, memberType: MemberType, memberId: String) async throws -> Outline {
        let body = try JSONSerialization.data(withJSONObject: [
            "member_type": memberType.rawValue,
            "member_id": memberId
        ])
        return try await request("/collections/\(id)/members", method: "POST", body: body)
    }

    func removeCollectionMember(id: String, memberType: MemberType, memberId: String) async throws {
        let path = "/collections/\(id)/members/\(memberType.rawValue)/\(memberId)"
        let _: EmptyResponse = try await request(path, method: "DELETE", allow204: true)
    }

    func reorderCollection(id: String, members: [(MemberType, String)]) async throws -> Outline {
        let serialized = members.map { [$0.0.rawValue, $0.1] }
        let body = try JSONSerialization.data(withJSONObject: ["members": serialized])
        return try await request("/collections/\(id)/reorder", method: "POST", body: body)
    }

    func createInlineNote(collectionId: String, title: String? = nil, body: String) async throws -> Outline {
        var payload: [String: Any] = ["body": body]
        if let title { payload["title"] = title }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/collections/\(collectionId)/notes", method: "POST", body: data)
    }

    func compileCollection(
        id: String,
        title: String? = nil,
        includeFullContent: Bool = false
    ) async throws -> Draft {
        var payload: [String: Any] = ["include_full_content": includeFullContent]
        if let title { payload["title"] = title }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/collections/\(id)/compile", method: "POST", body: data)
    }

    // MARK: - Chat (SSE)

    func streamChat(
        query: String,
        sourceTypes: [String]?,
        limit: Int = 8,
        history: [(role: String, content: String)] = []
    ) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(string: "/v1/chat", relativeTo: baseURL) else {
                        throw APIError.invalidURL
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let key = apiKey, !key.isEmpty {
                        req.setValue(key, forHTTPHeaderField: "X-API-Key")
                    }
                    var payload: [String: Any] = ["query": query, "limit": limit]
                    if let sourceTypes { payload["source_types"] = sourceTypes }
                    if !history.isEmpty {
                        payload["history"] = history.map { ["role": $0.role, "content": $0.content] }
                    }
                    req.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw APIError.http(status: -1, body: "")
                    }
                    if !(200..<300).contains(http.statusCode) {
                        var body = ""
                        for try await line in bytes.lines {
                            body += line + "\n"
                            if body.count > 500 { break }
                        }
                        throw APIError.http(status: http.statusCode, body: body)
                    }

                    var eventName: String?
                    for try await line in bytes.lines {
                        if line.isEmpty {
                            eventName = nil
                            continue
                        }
                        if line.hasPrefix("event:") {
                            eventName = String(line.dropFirst("event:".count))
                                .trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            guard let name = eventName else { continue }
                            let payload = String(line.dropFirst("data:".count))
                                .trimmingCharacters(in: .whitespaces)
                            guard
                                let data = payload.data(using: .utf8),
                                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                            else { continue }
                            if let event = ChatStreamEvent.parse(name: name, json: json) {
                                continuation.yield(event)
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Fact-check (SSE)

    // MARK: Readiness

    func readiness(draftId: String) async throws -> Readiness {
        try await request("/drafts/\(draftId)/readiness")
    }

    /// Set a fact-check claim aside, or bring it back.
    func dismissReadinessIssue(draftId: String, claimId: String, dismissed: Bool) async throws -> Readiness {
        let body = try JSONSerialization.data(withJSONObject: ["claim_id": claimId, "dismissed": dismissed])
        return try await request("/drafts/\(draftId)/readiness/dismiss", method: "POST", body: body)
    }

    /// Runs the fact-check if it's missing or out of date, then reports readiness.
    func streamReadiness(draftId: String) -> AsyncThrowingStream<ReadinessStreamEvent, Error> {
        sse(path: "/drafts/\(draftId)/readiness", payload: nil) { name, data in
            if name == "readiness" {
                return (try? JSONDecoder().decode(Readiness.self, from: data)).map { .readiness($0) }
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            switch FactCheckStreamEvent.parse(name: name, json: json) {
            case .extracted(let claims): return .extracted(count: claims.count)
            case .verdict: return .checked
            case .error(_, let claimId?) where !claimId.isEmpty: return .checked
            case .error(let message, _): return .error(message)
            default: return nil
            }
        }
    }

    /// A POST answered with server-sent events, each turned into an `Event` by `parse`
    /// (nil to skip it).
    private func sse<Event>(
        path: String,
        payload: [String: Any]?,
        parse: @escaping @Sendable (String, Data) -> Event?
    ) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(string: path, relativeTo: baseURL) else { throw APIError.invalidURL }
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let key = apiKey, !key.isEmpty {
                        req.setValue(key, forHTTPHeaderField: "X-API-Key")
                    }
                    req.httpBody = try JSONSerialization.data(withJSONObject: payload ?? [:])
                    req.timeoutInterval = 240
                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw APIError.http(status: -1, body: "")
                    }
                    if !(200..<300).contains(http.statusCode) {
                        var body = ""
                        for try await line in bytes.lines {
                            body += line + "\n"
                            if body.count > 500 { break }
                        }
                        throw APIError.http(status: http.statusCode, body: body)
                    }
                    var eventName: String?
                    for try await line in bytes.lines {
                        if line.isEmpty {
                            eventName = nil
                        } else if line.hasPrefix("event:") {
                            eventName = String(line.dropFirst("event:".count)).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:"), let name = eventName,
                                  let data = String(line.dropFirst("data:".count))
                                      .trimmingCharacters(in: .whitespaces).data(using: .utf8),
                                  let event = parse(name, data) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func streamFactCheck(
        draftId: String,
        selection: String?
    ) -> AsyncThrowingStream<FactCheckStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(
                        string: "/drafts/\(draftId)/factcheck",
                        relativeTo: baseURL
                    ) else {
                        throw APIError.invalidURL
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let key = apiKey, !key.isEmpty {
                        req.setValue(key, forHTTPHeaderField: "X-API-Key")
                    }
                    var payload: [String: Any] = [:]
                    if let selection, !selection.isEmpty {
                        payload["selection"] = selection
                    }
                    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
                    req.timeoutInterval = 240

                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw APIError.http(status: -1, body: "")
                    }
                    if !(200..<300).contains(http.statusCode) {
                        var body = ""
                        for try await line in bytes.lines {
                            body += line + "\n"
                            if body.count > 500 { break }
                        }
                        throw APIError.http(status: http.statusCode, body: body)
                    }

                    var eventName: String?
                    for try await line in bytes.lines {
                        if line.isEmpty {
                            eventName = nil
                            continue
                        }
                        if line.hasPrefix("event:") {
                            eventName = String(line.dropFirst("event:".count))
                                .trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            guard let name = eventName else { continue }
                            let payload = String(line.dropFirst("data:".count))
                                .trimmingCharacters(in: .whitespaces)
                            guard
                                let data = payload.data(using: .utf8),
                                let json = try? JSONSerialization.jsonObject(with: data)
                                    as? [String: Any]
                            else { continue }
                            if let event = FactCheckStreamEvent.parse(name: name, json: json) {
                                continuation.yield(event)
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Style check

    func stylePlans() async throws -> StylePlansResponse {
        try await request("/style/plans")
    }

    func getStyleCheck(draftId: String) async throws -> StyleCheck {
        try await request("/drafts/\(draftId)/style")
    }

    func decideStyleFlag(
        draftId: String,
        flagId: String,
        action: StyleFlagAction,
        text: String? = nil,
        complaint: String? = nil
    ) async throws -> StyleCheck {
        var payload: [String: Any] = ["action": action.rawValue]
        if let text { payload["text"] = text }
        if let complaint { payload["complaint"] = complaint }
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await request(
            "/drafts/\(draftId)/style/flags/\(flagId)", method: "POST", body: body
        )
    }

    func revertStyleFix(draftId: String, fixId: String, reverted: Bool) async throws -> StyleCheck {
        let body = try JSONSerialization.data(withJSONObject: ["reverted": reverted])
        return try await request(
            "/drafts/\(draftId)/style/fixes/\(fixId)", method: "POST", body: body
        )
    }

    func rewriteStyleSections(draftId: String) async throws -> StyleCheck {
        try await request(
            "/drafts/\(draftId)/style/rewrite", method: "POST", body: Data("{}".utf8)
        )
    }

    func applyStyleCheck(draftId: String) async throws -> StyleApplyResponse {
        try await request(
            "/drafts/\(draftId)/style/apply", method: "POST", body: Data("{}".utf8)
        )
    }

    /// Start a style check. The backend answers once the mechanical fixes are made
    /// (`started`), reports as the reading passes come back (`progress`), and sends the
    /// whole check again when they have finished (`done`).
    /// How often each style rule's flags were shown, approved, edited, and dismissed.
    func styleRuleStats() async throws -> RuleStatsResponse {
        try await request("/style/rules/stats")
    }

    /// Start a style check, or resume the draft's last one if the draft hasn't changed since,
    /// unless `fresh`.
    func streamStyleCheck(
        draftId: String,
        plan: String?,
        fresh: Bool = false
    ) -> AsyncThrowingStream<StyleStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(string: "/drafts/\(draftId)/style", relativeTo: baseURL) else {
                        throw APIError.invalidURL
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let key = apiKey, !key.isEmpty {
                        req.setValue(key, forHTTPHeaderField: "X-API-Key")
                    }
                    var payload: [String: Any] = [:]
                    if let plan, !plan.isEmpty { payload["plan"] = plan }
                    if fresh { payload["fresh"] = true }
                    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
                    // The reading passes take as long as the slowest; a rewrite longer still.
                    req.timeoutInterval = 600

                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw APIError.http(status: -1, body: "")
                    }
                    if !(200..<300).contains(http.statusCode) {
                        var body = ""
                        for try await line in bytes.lines {
                            body += line + "\n"
                            if body.count > 2000 { break }
                        }
                        throw APIError.http(status: http.statusCode, body: body)
                    }

                    var eventName: String?
                    for try await line in bytes.lines {
                        if line.isEmpty {
                            eventName = nil
                            continue
                        }
                        if line.hasPrefix("event:") {
                            eventName = String(line.dropFirst("event:".count))
                                .trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            guard let name = eventName else { continue }
                            let payload = String(line.dropFirst("data:".count))
                                .trimmingCharacters(in: .whitespaces)
                            if let event = StyleStreamEvent.parse(name: name, data: Data(payload.utf8)) {
                                continuation.yield(event)
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Admin

    func reindex() async throws -> [String: Int] {
        let body = try JSONSerialization.data(withJSONObject: [String: Any]())
        guard let url = URL(string: "/v1/admin/reindex", relativeTo: baseURL) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = apiKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-API-Key")
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw APIError.http(status: -1, body: "")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(
                status: http.statusCode,
                body: String(data: data, encoding: .utf8) ?? ""
            )
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Int] else {
            return [:]
        }
        return json
    }

    // MARK: - Core

    private func urlEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
    }

    private func request<T: Decodable>(
        _ path: String,
        method: String = "GET",
        body: Data? = nil,
        auth: Bool = true,
        allow204: Bool = false
    ) async throws -> T {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        if body != nil {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if auth, let key = apiKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-API-Key")
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw APIError.transport(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.http(status: -1, body: "")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw APIError.http(status: http.statusCode, body: body)
        }

        if allow204 && (http.statusCode == 204 || data.isEmpty) {
            return EmptyResponse() as! T
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }
}

struct EmptyResponse: Decodable {}

struct LLMKeyStatus: Decodable, Hashable {
    let isSet: Bool
    let source: String?

    enum CodingKeys: String, CodingKey {
        case isSet = "set"
        case source
    }
}

struct LLMKeysStatusResponse: Decodable {
    let keys: [String: LLMKeyStatus]
}
