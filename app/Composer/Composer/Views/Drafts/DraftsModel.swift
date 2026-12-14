import AppKit
import Foundation
import SwiftUI

@MainActor
final class DraftsModel: ObservableObject {
    enum ListState {
        case idle
        case loading
        case loaded([Draft])
        case error(String)
    }

    enum EditorState {
        case empty
        case loading
        case editing(Draft, NSAttributedString, String)
        case error(String)

        var originalMarkdown: String? {
            if case .editing(let draft, _, _) = self { return draft.body } else { return nil }
        }

        var currentMarkdown: String? {
            if case .editing(_, _, let md) = self { return md } else { return nil }
        }
    }

    enum AssistState {
        case idle
        case running(DraftAssistAction)
        case ready(DraftAssistAction, selection: NSRange, suggestion: String, check: AssistCheck?)
        case error(String)
    }

    enum FactCheckPhase {
        case idle
        case extracting(selection: String?)
        case verifying
        case done
        case error(String)
    }

    enum StylePhase {
        case idle
        case starting
        case ready
        case error(String)
    }

    @Published var listState: ListState = .idle
    @Published var editorState: EditorState = .empty
    /// A load running over content that's already displayed. Views overlay a
    /// delayed indicator rather than blanking the pane.
    @Published private(set) var isListReloading = false
    @Published private(set) var isEditorReloading = false
    @Published var selectedId: String?
    @Published var query: String = ""
    @Published var editorAttributed: NSAttributedString = NSAttributedString(string: "") {
        didSet { handleAttributedChange() }
    }
    @Published var isDirty: Bool = false
    @Published var titleDraft: String = ""
    @Published var statusDraft: DraftStatus = .wip
    @Published var assistState: AssistState = .idle
    @Published var sources: [DraftSource] = []
    @Published var factCheckPhase: FactCheckPhase = .idle
    @Published var factCheckClaims: [FactCheckClaimState] = []
    /// From the done event: claims the library bore on, and claims past the cap left unchecked
    @Published var factCheckFoundInLibrary = 0
    @Published var factCheckUnchecked: [String] = []
    /// Where the fact-checked passage starts in the editor's text
    var factCheckBase = 0
    // Style check: see DraftsModel+Style.swift
    @Published var stylePhase: StylePhase = .idle
    @Published var styleCheck: StyleCheck?
    @Published var stylePlans: StylePlansResponse?
    @Published var styleBusy: Bool = false
    @Published var styleNotice: String?
    @Published var styleNotApplied: [StyleNotApplied] = []
    var styleTask: Task<Void, Never>?
    /// The Markdown the check read. An edit since makes it stale: its positions no longer fit.
    var styleCheckedMarkdown: String?
    // Spelling and grammar, shown in the Style panel: see DraftsModel+Style.swift
    @Published var proofIssues: [ProofIssue] = []
    @Published var proofChecked = false
    var proofIgnored: Set<String> = []
    // Readiness, the Ready panel: see DraftsModel+Readiness.swift
    @Published var readinessPhase: ReadinessPhase = .idle
    @Published var readiness: Readiness?
    var readinessTask: Task<Void, Never>?
    @Published var pendingDelete: Draft?
    /// The draft whose History sheet is open
    @Published var historyDraftId: String?
    @Published var googleDocsPhase: GoogleDocsPhase = .idle

    let api: APIClient
    var autosaveTask: Task<Void, Never>?
    private let autosaveDelay: Duration = .milliseconds(1200)
    private var factCheckTask: Task<Void, Never>?

    init(api: APIClient) {
        self.api = api
    }

    deinit {
        autosaveTask?.cancel()
    }

    /// Keep what's already loaded on screen and flag the reload, rather than
    /// dropping to `.loading` and blanking the pane mid-browse.
    private func beginListLoad() {
        if case .loaded = listState { isListReloading = true } else { listState = .loading }
    }

    private func beginEditorLoad() {
        if case .editing = editorState { isEditorReloading = true } else { editorState = .loading }
    }

    func refreshList() {
        Task { [weak self] in
            guard let self else { return }
            self.beginListLoad()
            do {
                let response = try await self.api.listDrafts()
                self.listState = .loaded(response.drafts)
            } catch {
                self.listState = .error(error.localizedDescription)
            }
            self.isListReloading = false
        }
    }

    /// Asked before this model opens a draft. Returning true means the draft
    /// is already open elsewhere (its own window, which comes forward), so
    /// this model leaves it alone. Set only on the main window's model.
    var openElsewhere: ((String) -> Bool)?

    /// "Saved · 1,204 words · 3 sources", for the window subtitle.
    nonisolated static func statusLine(isDirty: Bool, words: Int, sources: Int) -> String {
        var parts = [isDirty ? "Unsaved changes" : "Saved"]
        parts.append(words == 1 ? "1 word" : "\(words.formatted()) words")
        if sources > 0 { parts.append(sources == 1 ? "1 source" : "\(sources) sources") }
        return parts.joined(separator: " · ")
    }

    nonisolated static func wordCount(_ text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    func select(_ id: String?) {
        if let id, id != selectedId, openElsewhere?(id) == true { return }
        autosaveTask?.cancel()
        // A style check belongs to the draft it read.
        if id != selectedId { cancelStyleCheck() }
        Task { [weak self] in
            guard let self else { return }
            if self.isDirty, case .editing = self.editorState {
                await self.saveNow()
            }
            self.selectedId = id
            guard let id else {
                self.editorState = .empty
                self.editorAttributed = NSAttributedString(string: "")
                self.isDirty = false
                self.titleDraft = ""
                self.statusDraft = .wip
                self.sources = []
                self.isEditorReloading = false
                return
            }
            self.beginEditorLoad()
            do {
                let draft = try await self.api.getDraft(id: id)
                let attributed = MarkdownConverter.attributedString(from: draft.body)
                self.editorState = .editing(draft, attributed, draft.body)
                self.editorAttributed = attributed
                self.titleDraft = draft.title ?? ""
                self.statusDraft = draft.status
                self.isDirty = false
                self.isEditorReloading = false
                await self.loadSources(for: id)
            } catch {
                self.isEditorReloading = false
                self.editorState = .error(error.localizedDescription)
            }
        }
    }

    func create() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let draft = try await self.api.createDraft(title: nil, body: "", status: .wip)
                self.refreshList()
                self.select(draft.id)
            } catch {
                self.listState = .error(error.localizedDescription)
            }
        }
    }

    func delete(_ draft: Draft) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.deleteDraft(id: draft.id)
                if self.selectedId == draft.id {
                    self.selectedId = nil
                    self.editorState = .empty
                    self.editorAttributed = NSAttributedString(string: "")
                    self.titleDraft = ""
                    self.statusDraft = .wip
                }
                self.refreshList()
            } catch {
                self.editorState = .error(error.localizedDescription)
            }
        }
    }

    func save() {
        Task { [weak self] in await self?.saveNow() }
    }

    // MARK: - History

    func showHistory() {
        guard case .editing(let draft, _, _) = editorState else { return }
        historyDraftId = draft.id
    }

    /// The editor's text as it stands, saved or not: what a restore would replace.
    var currentMarkdown: String {
        MarkdownConverter.markdown(from: editorAttributed)
    }

    /// Put an earlier version back. Unsaved edits are saved first, so the version the
    /// restore replaces, kept as a revision, is the one on screen.
    func restore(_ revision: DraftRevisionSummary) async throws {
        guard case .editing(let draft, _, _) = editorState else { return }
        if isDirty { await saveNow() }
        let restored = try await api.restoreDraftRevision(draftId: draft.id, revisionId: revision.id)
        loadIntoEditor(restored)
    }

    /// Show a draft the backend has just changed (a style check applied, say), as `select`
    /// loads one: the editor holds exactly the saved body, and nothing is left to save.
    func loadIntoEditor(_ draft: Draft) {
        autosaveTask?.cancel()
        let attributed = MarkdownConverter.attributedString(from: draft.body)
        editorState = .editing(draft, attributed, draft.body)
        editorAttributed = attributed
        titleDraft = draft.title ?? ""
        statusDraft = draft.status
        autosaveTask?.cancel()
        isDirty = false
        refreshList()
    }

    /// A cited quote dropped or pasted into the draft joins its Sources, as Quote to
    /// Draft does, when the library has the article it cites.
    func addSource(fromCitedQuote markdown: String) {
        guard let draftId = selectedId, let citation = QuotePrefill.citation(in: markdown) else { return }
        Task { [weak self] in
            guard let self else { return }
            if let resp = try? await self.api.addDraftSource(
                draftId: draftId, url: citation.url, excerpt: citation.excerpt),
               self.selectedId == draftId {
                self.sources = resp.sources
            }
        }
    }

    func loadSources(for draftId: String) async {
        do {
            let resp = try await api.listDraftSources(id: draftId)
            self.sources = resp.sources
        } catch {
            self.sources = []
        }
    }

    func removeSource(_ source: DraftSource) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.deleteDraftSource(draftId: source.draftId, sourceId: source.id)
                self.sources.removeAll { $0.id == source.id }
            } catch {
                print("removeSource failed: \(error)")
            }
        }
    }

    func reloadEditorTypeface() {
        guard case .editing(let draft, _, let original) = editorState else { return }
        let markdown = MarkdownConverter.markdown(from: editorAttributed)
        let attributed = MarkdownConverter.attributedString(from: markdown)
        editorAttributed = attributed
        editorState = .editing(draft, attributed, original)
    }

    /// Save a change the writer accepted from a tool (an Assist suggestion, a fact-check
    /// correction) at once, labeled with its origin, so the version it replaced is kept as a
    /// revision of its own in the draft's history rather than folded into the autosaves.
    func saveChange(origin: DraftChangeOrigin) {
        autosaveTask?.cancel()
        Task { [weak self] in await self?.saveNow(origin: origin) }
    }

    func saveNow(origin: DraftChangeOrigin = .edit) async {
        guard case .editing(let draft, _, _) = editorState else { return }
        let markdown = MarkdownConverter.markdown(from: editorAttributed)
        let title = titleDraft.isEmpty ? nil : titleDraft
        do {
            let updated = try await self.api.patchDraft(
                id: draft.id,
                title: .some(title),
                body: markdown,
                status: statusDraft,
                origin: origin
            )
            self.editorState = .editing(updated, self.editorAttributed, markdown)
            self.isDirty = false
            self.refreshList()
            // A save may have put the kept fact-check out of date
            if self.isReadyPanelOpen, !self.isReadinessChecking { self.refreshReadiness() }
        } catch {
            self.editorState = .error(error.localizedDescription)
        }
    }

    private func handleAttributedChange() {
        guard case .editing(let draft, _, let original) = editorState else { return }
        let current = MarkdownConverter.markdown(from: editorAttributed)
        editorState = .editing(draft, editorAttributed, current)
        let titleChanged = titleDraft != (draft.title ?? "")
        let statusChanged = statusDraft != draft.status
        isDirty = current != original || titleChanged || statusChanged
        if isDirty { scheduleAutosave() }
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.autosaveDelay)
            if Task.isCancelled { return }
            if self.isDirty {
                await self.saveNow()
            }
        }
    }

    func titleChanged() {
        guard case .editing(_, _, _) = editorState else { return }
        handleAttributedChange()
    }

    func statusChanged() {
        guard case .editing(_, _, _) = editorState else { return }
        handleAttributedChange()
    }

    func requestDelete(_ draft: Draft) {
        pendingDelete = draft
    }

    func filteredDrafts(_ drafts: [Draft]) -> [Draft] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return drafts }
        return drafts.filter { draft in
            if let t = draft.title?.lowercased(), t.contains(q) { return true }
            return draft.body.lowercased().contains(q)
        }
    }

    func runAssist(action: DraftAssistAction, selection: NSRange, selectionText: String?) {
        guard case .editing(let draft, _, _) = editorState else { return }
        assistState = .running(action)
        let payloadSelection = (selectionText?.isEmpty == false) ? selectionText : nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let response = try await self.api.assistDraft(
                    id: draft.id,
                    action: action,
                    selection: payloadSelection
                )
                self.assistState = .ready(
                    action, selection: selection, suggestion: response.suggestion, check: response.check
                )
            } catch {
                self.assistState = .error(error.localizedDescription)
            }
        }
    }

    func dismissAssist() {
        assistState = .idle
    }

    /// `selectionLocation` is where the selection starts in the editor, so the claims' offsets
    /// in it can be read as positions in the whole draft.
    func startFactCheck(selection: String?, selectionLocation: Int = 0) {
        guard case .editing(let draft, _, _) = editorState else { return }
        factCheckTask?.cancel()
        factCheckClaims = []
        factCheckFoundInLibrary = 0
        factCheckUnchecked = []
        factCheckBase = selection == nil ? 0 : selectionLocation
        factCheckPhase = .extracting(selection: selection)
        let stream = api.streamFactCheck(draftId: draft.id, selection: selection)
        factCheckTask = Task { [weak self] in
            do {
                for try await event in stream {
                    if Task.isCancelled { return }
                    await MainActor.run { self?.handleFactCheckEvent(event) }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    self?.factCheckPhase = .error(error.localizedDescription)
                }
            }
        }
    }

    func cancelFactCheck() {
        factCheckTask?.cancel()
        factCheckTask = nil
        factCheckPhase = .idle
        factCheckClaims = []
    }

    func markClaimApplied(_ claimId: String) {
        if let idx = factCheckClaims.firstIndex(where: { $0.id == claimId }) {
            factCheckClaims[idx].applied = true
        }
    }

    private func handleFactCheckEvent(_ event: FactCheckStreamEvent) {
        switch event {
        case .extracted(let claims):
            factCheckClaims = claims.map { c in
                FactCheckClaimState(
                    id: c.id,
                    claim: c.claim,
                    kind: c.kind,
                    offset: c.offset.map { factCheckBase + $0 },
                    status: .pending,
                    verdict: nil
                )
            }
            factCheckPhase = .verifying
        case .verdict(let claimId, let verdict, let explanation, let correction, let sources, let library):
            if let idx = factCheckClaims.firstIndex(where: { $0.id == claimId }) {
                factCheckClaims[idx].status = .verified
                factCheckClaims[idx].verdict = verdict
                factCheckClaims[idx].explanation = explanation
                factCheckClaims[idx].suggestedCorrection = correction
                factCheckClaims[idx].sources = sources
                factCheckClaims[idx].library = library
            }
        case .done(_, let foundInLibrary, let unchecked):
            factCheckFoundInLibrary = foundInLibrary
            factCheckUnchecked = unchecked
            factCheckPhase = .done
        case .error(let message, let claimId):
            if let claimId, let idx = factCheckClaims.firstIndex(where: { $0.id == claimId }) {
                factCheckClaims[idx].status = .failed(message)
            } else {
                factCheckPhase = .error(message)
            }
        }
    }
}
