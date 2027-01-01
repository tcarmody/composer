import Combine
import Foundation
import SwiftUI
import DPUI

@MainActor
final class AppState: ObservableObject {
    @Published var health: HealthStatus = .unknown
    @Published private(set) var backendReady: Bool = false
    /// The mode on screen, kept across launches.
    @Published var selectedTab: NavTab = UserDefaults.standard.string(forKey: "selectedTab").flatMap(NavTab.init(rawValue:)) ?? .library {
        didSet { UserDefaults.standard.set(selectedTab.rawValue, forKey: "selectedTab") }
    }
    @Published var apiKey: String = KeychainService.shared.apiKey ?? ""
    @Published var pendingDraftSelection: String?
    @Published var pendingItemSelection: String?
    @Published var pendingNoteSelection: String?
    @Published var backendStale: Bool = false
    @Published var isDraftPanelVisible: Bool = UserDefaults.standard.bool(forKey: "isDraftPanelVisible") {
        didSet { UserDefaults.standard.set(isDraftPanelVisible, forKey: "isDraftPanelVisible") }
    }
    /// The mode sidebar on the left. Shown unless the user has hidden it.
    @Published var isModeSidebarVisible: Bool = UserDefaults.standard.object(forKey: "isModeSidebarVisible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(isModeSidebarVisible, forKey: "isModeSidebarVisible") }
    }
    @Published var theme: AppTheme = AppearanceDefaults.loadTheme() {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: "appTheme")
        }
    }
    @Published var listDensity: ListDensity = AppearanceDefaults.loadDensity() {
        didSet { UserDefaults.standard.set(listDensity.rawValue, forKey: "listDensity") }
    }
    /// The single face chosen under Advanced. Kept, but unused, with a type theme.
    @Published var typeface: AppTypeface = AppearanceDefaults.loadTypeface() {
        didSet {
            UserDefaults.standard.set(typeface.rawValue, forKey: "appTypeface")
            applyTypefaces()
        }
    }
    @Published var typeTheme: TypeTheme = AppearanceDefaults.loadTypeTheme() {
        didSet {
            UserDefaults.standard.set(typeTheme.rawValue, forKey: "typeTheme")
            applyTypefaces()
        }
    }
    /// The Typefaces setting's Advanced choice: `typeface` replaces the theme.
    @Published var customTypeface: Bool = AppearanceDefaults.loadCustomTypeface() {
        didSet {
            UserDefaults.standard.set(customTypeface, forKey: "customTypeface")
            applyTypefaces()
        }
    }
    /// What the panes and the editor are set in: the type theme, or the
    /// single typeface under Advanced.
    var effectiveTypeface: AppTypeface { customTypeface ? typeface : .theme }

    private func applyTypefaces() {
        Typography.currentTypeface = effectiveTypeface
        Typography.currentTypeTheme = typeTheme
        draftsModel.reloadEditorTypeface()
        // NotesModel reload is on-demand via re-selection.
    }
    @Published var smartQuotesAutoConvert: Bool = AppState.loadSmartQuotesPref() {
        didSet { UserDefaults.standard.set(smartQuotesAutoConvert, forKey: "smartQuotesAutoConvert") }
    }

    private static func loadSmartQuotesPref() -> Bool {
        if UserDefaults.standard.object(forKey: "smartQuotesAutoConvert") == nil { return true }
        return UserDefaults.standard.bool(forKey: "smartQuotesAutoConvert")
    }

    let api = APIClient()
    let fontSizes = PaneFontSizes()
    let supervisor = BackendSupervisor()
    let draftsModel: DraftsModel

    /// Drafts open in windows of their own, by draft id, and the one whose window was
    /// key most recently. A quote from DataPoints goes there; with no draft window open
    /// it goes to the Draft pane.
    private var draftWindows: [String: DraftsModel] = [:]
    var frontDraftWindowID: String?

    private var healthPollTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var expectedCommit: String?

    init() {
        self.draftsModel = DraftsModel(api: api)
        draftsModel.openElsewhere = { [weak self] id in self?.surfaceDraftWindowIfOpen(id) ?? false }
        Typography.currentTypeface = AppearanceDefaults.loadCustomTypeface() ? AppearanceDefaults.loadTypeface() : .theme
        Typography.currentTypeTheme = AppearanceDefaults.loadTypeTheme()
        api.apiKey = apiKey.isEmpty ? nil : apiKey
        supervisor.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        Task { [weak self] in
            guard let self else { return }
            // Only manage a local Python process when pointed at localhost.
            if !self.api.isRemote {
                await self.supervisor.start()
            }
            await self.refreshHealth()
        }
        startHealthPolling()
    }

    /// Update the backend base URL, persist it, and re-evaluate the local
    /// supervisor + health. Ignores input that isn't a valid http(s) URL.
    func setBaseURL(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil, url.host != nil else { return }
        UserDefaults.standard.set(trimmed, forKey: APIClient.baseURLDefaultsKey)
        api.baseURL = url
        expectedCommit = nil  // reset stale tracking for the new target
        objectWillChange.send()
        Task { [weak self] in
            guard let self else { return }
            if self.api.isRemote {
                self.supervisor.stop()
            } else {
                await self.supervisor.start()
            }
            await self.refreshHealth()
        }
    }

    func setAPIKey(_ key: String) {
        apiKey = key
        api.apiKey = key.isEmpty ? nil : key
        KeychainService.shared.apiKey = key.isEmpty ? nil : key
    }

    func openDraft(id: String) {
        pendingDraftSelection = id
        selectedTab = .drafts
    }

    func openItem(id: String) {
        pendingItemSelection = id
        selectedTab = .library
    }

    /// The item id in a `composer://item/<id>` link, the URL DataPoints gets
    /// back when it sends an article here and opens from "Open in Composer".
    nonisolated static func itemID(fromLink url: URL) -> String? {
        guard url.scheme == "composer", url.host() == "item" else { return nil }
        let id = url.lastPathComponent
        return id.isEmpty || id == "/" ? nil : id
    }

    /// Opens a `composer://` link: `item/<id>` shows that item, `quote?…` appends a
    /// passage to the current draft. Returns false for links it doesn't know.
    @discardableResult
    func open(link url: URL) -> Bool {
        if let id = Self.itemID(fromLink: url) {
            openItem(id: id)
            return true
        }
        if let quote = QuoteLink(url: url) {
            receive(quote: quote)
            return true
        }
        return false
    }

    /// Appends a passage sent from DataPoints to the current draft, with its citation, or
    /// starts a draft with it when none is open. The article is recorded as a source of
    /// the draft when it is already in the library; an article sent a moment ago arrives
    /// with the next sync pull, so until then the quote is cited by its link alone.
    func receive(quote: QuoteLink) {
        Task { [weak self] in
            guard let self else { return }
            var source = quote.source
            if let id = source.itemId, (try? await self.api.getItem(id: id)) == nil {
                source = source.withoutItem
            }
            let body = QuotePrefill.build(
                selection: quote.text,
                source: source,
                smartQuotes: self.smartQuotesAutoConvert
            )
            do {
                if let id = self.frontDraftWindowID, let window = self.draftWindows[id] {
                    try await self.appendQuote(to: id, in: window, body: body, selection: quote.text, source: source)
                } else {
                    try await self.appendQuoteToCurrentDraft(body: body, selection: quote.text, source: source)
                }
            } catch {
                print("receive(quote:) failed: \(error)")
            }
        }
    }

    func openNote(id: String) {
        pendingNoteSelection = id
        selectedTab = .notes
    }

    func quoteAs(kind: QuoteKind, selection: String, source: QuoteSource) {
        let body = QuotePrefill.build(
            selection: selection,
            source: source,
            smartQuotes: smartQuotesAutoConvert
        )
        Task { [weak self] in
            guard let self else { return }
            do {
                switch kind {
                case .note:
                    let note = try await self.api.createNote(body: body)
                    self.openNote(id: note.id)
                case .draft:
                    let draft = try await self.api.createDraft(body: body)
                    self.loadDraftInPanel(id: draft.id)
                case .appendToDraft:
                    try await self.appendQuoteToCurrentDraft(
                        body: body,
                        selection: selection,
                        source: source
                    )
                }
            } catch {
                print("quoteAs failed: \(error)")
            }
        }
    }

    // MARK: - Draft windows and layouts

    /// A draft window is about to load `id`. The Draft pane lets go of that draft first,
    /// saving it, so the two never edit one draft at once.
    /// Drafts open in windows of their own, for the Drafts list's window glyph.
    @Published private(set) var draftWindowIDs: Set<String> = []
    /// A draft whose window should come forward; the main window's link
    /// handler opens it, which surfaces the existing window.
    @Published var draftWindowToSurface: String?

    /// One home per draft: the Drafts tab and the Draft pane don't open a draft
    /// that has a window; they bring the window forward instead.
    func surfaceDraftWindowIfOpen(_ id: String) -> Bool {
        guard draftWindows[id] != nil else { return false }
        draftWindowToSurface = id
        return true
    }

    func draftWindowOpened(_ id: String, model: DraftsModel) async {
        if draftsModel.selectedId == id {
            if draftsModel.isDirty { await draftsModel.saveNow() }
            draftsModel.select(nil)
        }
        draftWindows[id] = model
        draftWindowIDs.insert(id)
        frontDraftWindowID = id
    }

    func draftWindowClosed(_ id: String) {
        draftWindows[id] = nil
        draftWindowIDs.remove(id)
        if frontDraftWindowID == id { frontDraftWindowID = nil }
        draftsModel.refreshList()
    }

    /// Whether `id` is open in a window of its own.
    func hasDraftWindow(_ id: String) -> Bool { draftWindows[id] != nil }

    /// The id for File > New Draft Window and Open Draft in Window: the Draft pane's
    /// draft when `movingPaneDraft` and it has one, otherwise a new draft.
    func draftIDForNewWindow(movingPaneDraft: Bool) async -> String? {
        if movingPaneDraft, let current = draftsModel.selectedId { return current }
        return try? await api.createDraft().id
    }

    /// `composer://draft`: DataPoints' Quoting and Writing layouts ask for the draft
    /// window with it.
    nonisolated static func isDraftWindowLink(_ url: URL) -> Bool {
        url.scheme == "composer" && url.host() == "draft"
    }

    /// The draft a `composer://draft` link shows: the one whose window was last in
    /// front, else the Draft pane's, else the most recently edited, else a new one.
    func draftIDForDraftWindowLink() async -> String? {
        if let id = frontDraftWindowID, draftWindows[id] != nil { return id }
        if let id = draftsModel.selectedId { return id }
        if let recent = try? await api.listDrafts().drafts.first { return recent.id }
        return try? await api.createDraft().id
    }

    /// View > Reading, Quoting and Writing Layout: three arrangements of this window's
    /// panes, not modes. Each pane keeps its own toggle.
    enum LayoutPreset: String, CaseIterable, Identifiable {
        case reading, quoting, writing

        var id: String { rawValue }

        var title: String {
            switch self {
            case .reading: return "Reading Layout"
            case .quoting: return "Quoting Layout"
            case .writing: return "Writing Layout"
            }
        }

        /// ⌥⌘1, ⌥⌘2, ⌥⌘3: ⌘1 to ⌘5 already switch sections.
        var key: KeyEquivalent {
            switch self {
            case .reading: return "1"
            case .quoting: return "2"
            case .writing: return "3"
            }
        }
    }

    /// A preset's request to set the main window's draft panel width.
    struct SplitRequest: Equatable {
        let id: Int
        let share: WindowLayout.Share
    }

    /// A request to tile a draft window on the screen's right-hand side.
    struct TileRequest: Equatable {
        let id: Int
        let draftID: String
        let share: WindowLayout.Share
    }

    @Published var splitRequest: SplitRequest?
    @Published var tileRequest: TileRequest?
    private var layoutRequestCount = 0

    func tile(draftWindow draftID: String, share: WindowLayout.Share) {
        layoutRequestCount += 1
        tileRequest = TileRequest(id: layoutRequestCount, draftID: draftID, share: share)
    }

    func apply(_ preset: LayoutPreset) {
        if preset == .quoting {
            layoutRequestCount += 1
            splitRequest = SplitRequest(id: layoutRequestCount, share: .half)
        }
        switch preset {
        case .reading:
            // The sidebar and what you are reading; no draft.
            if selectedTab == .drafts { selectedTab = .library }
            isModeSidebarVisible = true
            isDraftPanelVisible = false
        case .quoting:
            // What you are reading beside the draft, at equal widths.
            if selectedTab == .drafts { selectedTab = .library }
            isModeSidebarVisible = false
            isDraftPanelVisible = true
        case .writing:
            // The draft alone, at full width.
            isModeSidebarVisible = false
            selectedTab = .drafts
        }
    }

    /// True when the side panel has a draft loaded that we can append to.
    var hasCurrentDraft: Bool {
        draftsModel.selectedId != nil
    }

    private func appendQuoteToCurrentDraft(
        body: String,
        selection: String,
        source: QuoteSource
    ) async throws {
        guard let draftId = draftsModel.selectedId else {
            // No current draft — fall back to creating a new one.
            let draft = try await api.createDraft(body: body)
            loadDraftInPanel(id: draft.id)
            return
        }
        try await appendQuote(to: draftId, in: draftsModel, body: body, selection: selection, source: source)
        isDraftPanelVisible = true
    }

    /// Saves what `model` has unsaved, appends the quote on the backend, and reloads the
    /// editor to show it.
    private func appendQuote(
        to draftId: String,
        in model: DraftsModel,
        body: String,
        selection: String,
        source: QuoteSource
    ) async throws {
        if model.isDirty { await model.saveNow() }
        _ = try await api.appendToDraft(
            id: draftId,
            text: body,
            sourceItemId: source.itemId,
            excerpt: selection
        )
        model.select(draftId)
        draftsModel.refreshList()
    }

    func loadDraftInPanel(id: String) {
        isDraftPanelVisible = true
        draftsModel.refreshList()
        draftsModel.select(id)
    }

    func toggleDraftPanel() {
        isDraftPanelVisible.toggle()
    }

    func toggleModeSidebar() {
        isModeSidebarVisible.toggle()
    }

    func startHealthPolling() {
        healthPollTask?.cancel()
        healthPollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshHealth()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func refreshHealth() async {
        do {
            let resp = try await api.health()
            health = .ok(version: resp.version, schemaVersion: resp.schemaVersion)
            backendReady = true
            await checkStale(against: resp.commit)
        } catch {
            health = .unreachable(error.localizedDescription)
            backendReady = false
        }
    }

    private func checkStale(against backendCommit: String?) async {
        // The local-git-HEAD comparison is only meaningful against a backend we
        // spawned from this repo; a cloud backend is never "stale" by that rule.
        guard !api.isRemote else {
            backendStale = false
            return
        }
        if expectedCommit == nil {
            expectedCommit = await readLocalCommit(repo: supervisor.projectRootPath)
        }
        guard let expected = expectedCommit, !expected.isEmpty,
              let actual = backendCommit, !actual.isEmpty,
              actual != "unknown" else {
            backendStale = false
            return
        }
        backendStale = (expected != actual)
    }
}

private func readLocalCommit(repo: String) async -> String? {
    await Task.detached {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", repo, "rev-parse", "--short", "HEAD"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do { try proc.run() } catch { return nil }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (s?.isEmpty == false) ? s : nil
    }.value
}

enum HealthStatus: Equatable {
    case unknown
    case ok(version: String, schemaVersion: Int)
    case unreachable(String)
}

enum NavTab: String, CaseIterable, Identifiable {
    case library = "Library"
    case collections = "Collections"
    case notes = "Notes"
    case drafts = "Drafts"
    case ask = "Ask"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .library: return "tray.full"
        case .collections: return "rectangle.stack"
        case .notes: return "note.text"
        case .drafts: return "doc.text"
        case .ask: return FeatureSymbol.ask
        }
    }
}
