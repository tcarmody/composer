import SwiftUI
import DPUI

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @AppStorage("settingsSelectedTab") private var selectedTab: SettingsTab = .general

    enum SettingsTab: String, Hashable {
        case general, ai, appearance, editor, style
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsPane()
                .tabItem { Label("General", systemImage: "gear") }
                .tag(SettingsTab.general)

            AISettingsPane()
                .tabItem { Label("AI", systemImage: FeatureSymbol.modelSettings) }
                .tag(SettingsTab.ai)

            AppearanceSettingsPane()
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
                .tag(SettingsTab.appearance)

            EditorSettingsPane()
                .tabItem { Label("Editor", systemImage: "square.and.pencil") }
                .tag(SettingsTab.editor)

            StyleSettingsPane()
                .tabItem { Label("Style", systemImage: "textformat.abc") }
                .tag(SettingsTab.style)
        }
        .frame(width: 520, height: 540)
        .environmentObject(app)
    }
}

// MARK: - General (Backend + API Key)

private struct GeneralSettingsPane: View {
    @EnvironmentObject private var app: AppState
    @State private var draftKey: String = ""
    @State private var draftBaseURL: String = ""

    var body: some View {
        Form {
            Section("Backend") {
                LabeledContent("Base URL") {
                    HStack {
                        TextField("https://…", text: $draftBaseURL)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") {
                            app.setBaseURL(draftBaseURL)
                        }
                        .disabled(draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            == app.api.baseURL.absoluteString)
                    }
                }
                LabeledContent("Status") {
                    HealthBadge(status: app.health)
                }

                if app.api.isRemote {
                    Text("Connected to a remote backend. The local Python process isn't managed from here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("Process") {
                        Text(app.supervisor.status.shortLabel)
                            .foregroundStyle(processStatusColor)
                    }
                    LabeledContent("Project root") {
                        Text(app.supervisor.projectRootPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    HStack {
                        Button("Start") {
                            Task { await app.supervisor.start() }
                        }
                        .disabled(!canStart)
                        Button("Stop") {
                            app.supervisor.stop()
                        }
                        .disabled(!canStop)
                        Button("Restart") {
                            app.supervisor.restart()
                        }
                        .disabled(app.supervisor.status == .starting)
                    }
                    if case .failed(let msg) = app.supervisor.status {
                        Label(msg, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if !app.supervisor.recentLog.isEmpty {
                        ScrollView {
                            Text(app.supervisor.recentLog)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(Spacing.small)
                        }
                        .frame(height: 120)
                        .background(Color(nsColor: .textBackgroundColor))
                        .cornerRadius(4)
                    }
                }
            }

            Section("API Key") {
                SecureField("X-API-Key (leave blank if auth is disabled)", text: $draftKey)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Save") {
                        app.setAPIKey(draftKey)
                        Task { await app.refreshHealth() }
                    }
                    .disabled(draftKey == app.apiKey)
                    Button("Clear") {
                        draftKey = ""
                        app.setAPIKey("")
                        Task { await app.refreshHealth() }
                    }
                }
            }

            GoogleSettingsSection()
        }
        .formStyle(.grouped)
        .onAppear {
            draftKey = app.apiKey
            draftBaseURL = app.api.baseURL.absoluteString
        }
    }

    private var canStart: Bool {
        switch app.supervisor.status {
        case .stopped, .failed: return true
        default: return false
        }
    }

    private var canStop: Bool {
        if case .running = app.supervisor.status { return true }
        return false
    }

    private var processStatusColor: Color {
        switch app.supervisor.status {
        case .running: return .green
        case .externallyManaged: return .blue
        case .starting: return .secondary
        case .stopped: return .secondary
        case .failed: return .red
        }
    }
}

// MARK: - Google (Send to Google Docs)

/// The Google account Send to Google Docs uses. Signing in also happens on the first send; this
/// is where to see the account or sign out.
private struct GoogleSettingsSection: View {
    @EnvironmentObject private var app: AppState
    @State private var status: GoogleStatus?
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        Section("Google Docs") {
            if let status {
                if !status.configured {
                    Text("Sign-in isn't set up on this backend. Add GOOGLE_OAUTH_CLIENT_ID and GOOGLE_OAUTH_CLIENT_SECRET to Composer's .env, then restart it.")
                        .foregroundStyle(.secondary)
                } else if status.connected {
                    LabeledContent("Signed in as", value: status.account ?? "a Google account")
                    Button("Sign Out") { Task { await signOut() } }.disabled(busy)
                } else {
                    Text("Not signed in. Composer creates Docs in a \"Composer drafts\" folder and can reach only what it creates.")
                        .foregroundStyle(.secondary)
                    Button("Sign In to Google…") { Task { await signIn() } }.disabled(busy)
                }
            } else {
                Text(message ?? "Checking…").foregroundStyle(.secondary)
            }
            if status != nil, let message {
                Text(message).foregroundStyle(.secondary)
            }
        }
        .task { await refresh() }
    }

    private func refresh() async {
        do {
            status = try await app.api.googleStatus()
        } catch {
            message = "Couldn't reach the backend: \(error.localizedDescription)"
        }
    }

    private func signIn() async {
        busy = true
        defer { busy = false }
        do {
            NSWorkspace.shared.open(try await app.api.googleSignIn())
            message = "Finish signing in in your browser."
            for _ in 0..<90 {
                try await Task.sleep(for: .seconds(2))
                let now = try await app.api.googleStatus()
                if now.connected { status = now; message = nil; return }
            }
            message = "Sign-in didn't finish. Try again."
        } catch {
            message = GoogleErrorDetail.from(error)?.message ?? error.localizedDescription
        }
    }

    private func signOut() async {
        busy = true
        defer { busy = false }
        do {
            status = try await app.api.googleSignOut()
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - AI (LLM Keys + Index)

private struct AISettingsPane: View {
    @EnvironmentObject private var app: AppState
    @State private var reindexState: ReindexState = .idle
    @State private var llmKeys: [String: LLMKeyStatus] = [:]
    @State private var keyDrafts: [String: String] = [:]
    @State private var llmKeysWorking: Bool = false
    @State private var llmKeysError: String?

    private struct LLMKeyDef {
        let name: String
        let label: String
        let placeholder: String
        let description: String
    }

    private let llmKeyDefs: [LLMKeyDef] = [
        .init(
            name: "anthropic",
            label: "Anthropic",
            placeholder: "sk-ant-…",
            description: "Powers draft Assist, item summaries, Ask chat, and the style check."
        ),
        .init(
            name: "openai",
            label: "OpenAI",
            placeholder: "sk-…",
            description: "Optional. Reserved for OpenAI-backed features."
        ),
        .init(
            name: "voyage",
            label: "Voyage",
            placeholder: "pa-…",
            description: "Powers vector search embeddings."
        ),
        .init(
            name: "gemini",
            label: "Gemini",
            placeholder: "AIza…",
            description: "Optional. Offers the Gemini models in the style check."
        ),
        .init(
            name: "exa",
            label: "Exa",
            placeholder: "Exa API key",
            description: "Optional. Fact-checks search the web with Exa instead of Claude’s web search."
        ),
    ]

    enum ReindexState: Equatable {
        case idle
        case running
        case done(counts: [String: Int], at: Date)
        case error(String)
    }

    var body: some View {
        Form {
            Section("LLM Keys") {
                ForEach(llmKeyDefs, id: \.name) { def in
                    llmKeyRow(def)
                }
                if let err = llmKeysError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text("Stored on the backend at data/secrets.json with mode 0600. UI-set keys override the corresponding environment variables.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Index") {
                HStack {
                    Button {
                        runReindex()
                    } label: {
                        if case .running = reindexState {
                            HStack(spacing: Spacing.small) {
                                ProgressView().controlSize(.small)
                                Text("Rebuilding…")
                            }
                        } else {
                            Text("Rebuild search index")
                        }
                    }
                    .disabled(reindexState == .running)
                    Spacer()
                }
                reindexStatusView
            }
        }
        .formStyle(.grouped)
        .onAppear { loadLLMKeys() }
    }

    @ViewBuilder
    private func llmKeyRow(_ def: LLMKeyDef) -> some View {
        let status = llmKeys[def.name]
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: Spacing.tight) {
                    Text(def.label).font(.subheadline).bold()
                    Text(def.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(statusLabel(for: status))
                    .font(.caption)
                    .foregroundStyle(statusColor(for: status))
            }
            SecureField(def.placeholder, text: draftBinding(for: def.name))
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Save") { saveKey(def.name) }
                    .disabled(
                        (keyDrafts[def.name] ?? "").isEmpty || llmKeysWorking
                    )
                if status?.source == "file" {
                    Button("Clear", role: .destructive) { clearKey(def.name) }
                        .disabled(llmKeysWorking)
                }
                if llmKeysWorking {
                    ProgressView().controlSize(.small)
                }
                Spacer()
            }
        }
        .padding(.vertical, Spacing.xsmall)
    }

    private func draftBinding(for name: String) -> Binding<String> {
        Binding(
            get: { keyDrafts[name] ?? "" },
            set: { keyDrafts[name] = $0 }
        )
    }

    private func statusLabel(for status: LLMKeyStatus?) -> String {
        guard let status else { return "Loading…" }
        if !status.isSet { return "Not configured" }
        switch status.source {
        case "file": return "Set via UI"
        case "env": return "Set via environment"
        default: return "Set"
        }
    }

    private func statusColor(for status: LLMKeyStatus?) -> Color {
        guard let status else { return .secondary }
        return status.isSet ? .green : .orange
    }

    private func loadLLMKeys() {
        Task {
            do {
                let keys = try await app.api.getLLMKeys()
                llmKeys = keys
                llmKeysError = nil
            } catch {
                llmKeysError = error.localizedDescription
            }
        }
    }

    private func saveKey(_ name: String) {
        let value = keyDrafts[name] ?? ""
        guard !value.isEmpty else { return }
        llmKeysWorking = true
        llmKeysError = nil
        Task {
            defer { llmKeysWorking = false }
            do {
                let keys = try await app.api.setLLMKey(name, value: value)
                llmKeys = keys
                keyDrafts[name] = ""
            } catch {
                llmKeysError = error.localizedDescription
            }
        }
    }

    private func clearKey(_ name: String) {
        llmKeysWorking = true
        llmKeysError = nil
        Task {
            defer { llmKeysWorking = false }
            do {
                let keys = try await app.api.clearLLMKey(name)
                llmKeys = keys
            } catch {
                llmKeysError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private var reindexStatusView: some View {
        switch reindexState {
        case .idle:
            Text("Re-chunks and re-embeds every item, note, and draft. Useful after changing embedding settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .running:
            Text("This may take a minute for large archives.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .done(let counts, let at):
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Text(summary(counts))
                    .font(.caption)
                Text("Last run \(at, format: .relative(presentation: .named))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .error(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func summary(_ counts: [String: Int]) -> String {
        let items = counts["item", default: 0]
        let notes = counts["note", default: 0]
        let drafts = counts["draft", default: 0]
        return "Indexed \(items) item chunks, \(notes) note chunks, \(drafts) draft chunks."
    }

    private func runReindex() {
        reindexState = .running
        Task {
            do {
                let counts = try await app.api.reindex()
                reindexState = .done(counts: counts, at: Date())
            } catch {
                reindexState = .error(error.localizedDescription)
            }
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettingsPane: View {
    @EnvironmentObject private var app: AppState

    /// The Typefaces picker's selection: a type theme, or nil for Advanced.
    private var typeChoice: Binding<TypeTheme?> {
        Binding(
            get: { app.customTypeface ? nil : app.typeTheme },
            set: { choice in
                if let choice { app.typeTheme = choice }
                app.customTypeface = choice == nil
            })
    }

    var body: some View {
        Form {
            Section("Theme") {
                Picker("Theme", selection: $app.theme) {
                    ForEach(AppTheme.allCases) { t in
                        Text(t.label).tag(t)
                    }
                }
                Text(app.theme.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("List") {
                Picker("Density", selection: $app.listDensity) {
                    ForEach(ListDensity.allCases) { d in
                        Text(d.label).tag(d)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Picker("Typefaces", selection: typeChoice) {
                    ForEach(TypeTheme.allCases) { t in
                        Text(t.label).tag(TypeTheme?.some(t))
                    }
                    Divider()
                    Text("Advanced").tag(TypeTheme?.none)
                }
                if app.customTypeface {
                    Picker("Typeface", selection: $app.typeface) {
                        ForEach(AppTypeface.choices) { f in
                            Text(f.label).tag(f)
                        }
                    }
                }
            } header: {
                Text("Type")
            } footer: {
                Text(app.customTypeface
                     ? "One typeface for the panes and the draft text."
                     : "\(app.typeTheme.description). Row titles and draft headings take the headline face.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Editor

private struct EditorSettingsPane: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        Form {
            Section("Smart Quotes") {
                Toggle("Convert straight quotes automatically", isOn: $app.smartQuotesAutoConvert)
                Text("Straight quotes (\") become curly quotes (\u{201C}\u{201D}) as you type in a note or a draft, and when a note, story, or other document is sent to a draft. Code is left as typed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

#Preview {
    SettingsView()
        .environmentObject(AppState())
}

// MARK: - Style (how each rule fares)

/// How often each style rule's flags were shown, and what you did with them, from the checker's
/// dismissal record. A rule you keep dismissing is a question about the guide, not the copy.
private struct StyleSettingsPane: View {
    @EnvironmentObject private var app: AppState
    @State private var stats: RuleStatsResponse?
    @State private var error: String?
    @State private var recent = false

    private var rows: [(RuleStatsResponse.Rule, RuleStatsResponse.Figures)] {
        (stats?.rules ?? [])
            .map { ($0, recent ? $0.last30Days : $0.allTime) }
            .filter { $0.1.shown > 0 || $0.1.decided > 0 }
            .sorted { a, b in
                let ra = a.1.dismissalRate ?? 0, rb = b.1.dismissalRate ?? 0
                return ra != rb ? ra > rb : a.1.decided > b.1.decided
            }
    }

    var body: some View {
        Form {
            Section {
                Picker("Span", selection: $recent) {
                    Text("All time").tag(false)
                    Text("Last 30 days").tag(true)
                }
                .pickerStyle(.segmented)
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if stats == nil {
                    ProgressView().controlSize(.small)
                } else if rows.isEmpty {
                    Text(recent ? "Nothing in the last 30 days."
                                : "No style flags yet. Run a style check and decide its flags, and the counts start here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 6) {
                        GridRow {
                            Text("Rule").gridColumnAlignment(.leading)
                            Text("Shown"); Text("Approved"); Text("Edited"); Text("Dismissed"); Text("Accepted")
                        }
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        Divider().gridCellUnsizedAxes(.horizontal)
                        ForEach(rows, id: \.0.id) { rule, n in
                            GridRow {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(rule.ruleId)
                                    if !rule.guide.isEmpty {
                                        Text(rule.guide).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Text("\(n.shown)"); Text("\(n.approved)"); Text("\(n.edited)")
                                Text("\(n.dismissed)")
                                    .foregroundStyle(oftenDismissed(n) ? .orange : .primary)
                                Text(n.acceptanceRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—")
                            }
                            .font(.caption)
                            .monospacedDigit()
                        }
                    }
                }
            } header: {
                Text("Style rules")
            } footer: {
                Text("Accepted is approved or edited, out of those decided. Most dismissed first.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    private func oftenDismissed(_ n: RuleStatsResponse.Figures) -> Bool {
        n.dismissed >= (stats?.threshold ?? 3) && (n.dismissalRate ?? 0) > 0.5
    }

    private func load() async {
        do {
            stats = try await app.api.styleRuleStats()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
