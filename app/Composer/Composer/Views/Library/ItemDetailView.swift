import SwiftUI
import DPUI

struct ItemDetailView: View {
    @ObservedObject var model: LibraryModel
    @EnvironmentObject private var app: AppState
    @Environment(\.composerTypeface) private var typeface
    @State private var showDeleteConfirm = false
    @State private var pendingDelete: Item?

    var body: some View {
        // The surface wraps the whole switch, not just the loaded case, so the
        // empty and error states stay in the palette too.
        Group {
            detail
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .composerSurface(.reading)
        .reloadIndicator(model.isDetailReloading)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.detailState {
        case .empty:
            ContentUnavailableView(
                "Select an item",
                systemImage: "tray.full",
                description: Text("Pick an item from the library to see its contents.")
            )
        case .loading:
            DelayedProgressView()
        case .error(let msg):
            ContentUnavailableView(
                "Failed to load",
                systemImage: "exclamationmark.triangle",
                description: Text(msg)
            )
        case .loaded(let item):
            itemView(item)
                .confirmationDialog(
                    "Delete this item?",
                    isPresented: $showDeleteConfirm,
                    presenting: pendingDelete
                ) { item in
                    Button("Delete", role: .destructive) { model.delete(item) }
                    Button("Cancel", role: .cancel) {}
                } message: { item in
                    Text("\"\(item.title)\" will be permanently removed.")
                }
        }
    }

    @ViewBuilder
    private func itemView(_ item: Item) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xlarge) {
                header(item)
                if let summary = item.summary, !summary.isEmpty {
                    section("Summary", sendableText: summary, item: item) {
                        RichContentView(content: summary, hasCurrentDraft: app.hasCurrentDraft) { kind, text in
                            app.quoteAs(kind: kind, selection: text, source: item.quoteSource)
                        }
                    }
                }
                if !item.keyPoints.isEmpty {
                    section(
                        "Key points",
                        sendableText: item.keyPoints.map { "- \($0)" }.joined(separator: "\n"),
                        item: item
                    ) {
                        VStack(alignment: .leading, spacing: Spacing.small) {
                            ForEach(Array(item.keyPoints.enumerated()), id: \.offset) { _, kp in
                                HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                                    Text("•").foregroundStyle(.secondary)
                                    RichContentView(content: kp, hasCurrentDraft: app.hasCurrentDraft) { kind, text in
                                        app.quoteAs(kind: kind, selection: text, source: item.quoteSource)
                                    }
                                }
                            }
                        }
                    }
                }
                if !item.keywords.isEmpty {
                    HStack {
                        ForEach(item.keywords, id: \.self) { kw in
                            Text(kw)
                                .paneFont(.caption)
                                .padding(.horizontal, Spacing.small).padding(.vertical, Spacing.tight)
                                .background(Color.secondary.opacity(0.12))
                                .clipShape(Capsule())
                        }
                    }
                }
                if let content = item.content, !content.isEmpty {
                    section("Full text") {
                        RichContentView(content: content, hasCurrentDraft: app.hasCurrentDraft) { kind, text in
                            app.quoteAs(kind: kind, selection: text, source: item.quoteSource)
                        }
                    }
                }
                if !item.relatedLinks.isEmpty {
                    section("Related") {
                        VStack(alignment: .leading, spacing: Spacing.small) {
                            ForEach(item.relatedLinks, id: \.url) { link in
                                if let url = URL(string: link.url) {
                                    Link(link.title ?? link.url, destination: url)
                                        .paneFont(.body)
                                } else {
                                    Text(link.title ?? link.url).paneFont(.body)
                                }
                            }
                        }
                    }
                }
                actionFooter(item)
            }
            .padding(Spacing.xxlarge)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .paneTypeface(size: 14)
        .toolbar { itemToolbar(item) }
    }

    @ViewBuilder
    private func header(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            // Source in the accent, as in DataPoints' reader header
            // (datapoints-common docs/UI-LANGUAGE.md). The actions that used
            // to share this row are in the toolbar and the Actions footer.
            Text(sourceLine(item))
                .paneFont(.caption, weight: .semibold)
                .foregroundStyle(.tint)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(verboseSourceLine(item))
            Text(item.title)
                .paneFont(.title2).bold()
            HStack(spacing: Spacing.small) {
                if let author = item.author, !author.isEmpty {
                    Text(author)
                }
                if item.author != nil, item.publishedAt != nil {
                    Text("·")
                }
                if let published = item.publishedAt {
                    Text(BackendDate.dateTime(published))
                }
                if let urlString = item.url, let url = URL(string: urlString) {
                    Text("·")
                    Link("original", destination: url)
                }
            }
            .paneFont(.caption)
            .foregroundStyle(.secondary)
            if let err = model.actionError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .paneFont(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: - Actions

    /// One item action, described once and rendered by both the toolbar and
    /// the end-of-item footer, the way DataPoints' ReaderAction feeds every
    /// surface, so the two can't drift.
    private struct DetailAction: Identifiable {
        let id: String
        let title: String
        let runningTitle: String
        let systemImage: String
        let isRunning: Bool
        let help: String
        var role: ButtonRole? = nil
        let perform: () -> Void
    }

    private func actions(for item: Item) -> [DetailAction] {
        var list: [DetailAction] = []
        if let content = item.content, !content.isEmpty {
            list.append(DetailAction(
                id: "summarize", title: "Summarize", runningTitle: "Summarizing…",
                systemImage: FeatureSymbol.summarize, isRunning: model.isSummarizing,
                help: "Generate a fresh summary and key points"
            ) { model.summarize(item) })
        }
        if let url = item.url, !url.isEmpty {
            list.append(DetailAction(
                id: "fetch", title: "Fetch Full Text", runningTitle: "Fetching…",
                systemImage: "doc.text.magnifyingglass", isRunning: model.isFetchingContent,
                help: "Fetch the original article and replace the full text"
            ) { model.fetchContent(item) })
        }
        if item.source == "datapoints" {
            list.append(DetailAction(
                id: "refresh", title: "Refresh from DataPoints", runningTitle: "Refreshing…",
                systemImage: "arrow.clockwise", isRunning: model.isRefreshing,
                help: "Re-fetch latest content from DataPoints"
            ) { model.refreshFromSource(item) })
        }
        list.append(DetailAction(
            id: "archive", title: item.isArchived ? "Unarchive" : "Archive", runningTitle: "",
            systemImage: item.isArchived ? "tray.and.arrow.up" : "archivebox", isRunning: false,
            help: item.isArchived ? "Return this item to the library" : "Move this item to Archived"
        ) { model.toggleArchive(item) })
        list.append(DetailAction(
            id: "delete", title: "Delete…", runningTitle: "", systemImage: "trash",
            isRunning: false, help: "Delete this item permanently", role: .destructive
        ) {
            pendingDelete = item
            showDeleteConfirm = true
        })
        return list
    }

    @ViewBuilder
    private func actionLabel(_ action: DetailAction) -> some View {
        if action.isRunning {
            HStack(spacing: Spacing.small) {
                ProgressView().controlSize(.small)
                Text(action.runningTitle)
            }
        } else {
            Label(action.title, systemImage: action.systemImage)
        }
    }

    /// Summarize and Share stay on the toolbar; the rest share one menu,
    /// keeping the toolbar short (MACUX.md).
    @ToolbarContentBuilder
    private func itemToolbar(_ item: Item) -> some ToolbarContent {
        let all = actions(for: item)
        ToolbarItemGroup(placement: .primaryAction) {
            if let summarize = all.first(where: { $0.id == "summarize" }) {
                Button(action: summarize.perform) { actionLabel(summarize) }
                    .disabled(model.runningAction != nil)
                    .help(summarize.help)
            }
            if let link = item.url.flatMap({ URL(string: $0) }), link.scheme?.hasPrefix("http") == true {
                ShareLink(item: link) { Label("Share", systemImage: "square.and.arrow.up") }
                    .help("Share the article's link")
            }
            Menu {
                ForEach(all.filter { $0.id != "summarize" }) { action in
                    if action.role == .destructive { Divider() }
                    Button(role: action.role, action: action.perform) {
                        Label(action.title, systemImage: action.systemImage)
                    }
                    .disabled(model.runningAction != nil)
                }
            } label: {
                Label("Item Actions", systemImage: "ellipsis.circle")
            }
            .help("Item actions")
            .accessibilityLabel("Item actions")
        }
    }

    /// End-of-item actions: finishing the item is when they get used, and
    /// the cursor is already down here. Scrolls with the text, after a rule,
    /// as in DataPoints' reader.
    private func actionFooter(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            Divider()
            Text("Actions")
                .paneFont(.caption, weight: .semibold)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: Spacing.small, alignment: .leading)],
                      alignment: .leading, spacing: Spacing.small) {
                ForEach(actions(for: item)) { action in
                    Button(role: action.role, action: action.perform) { actionLabel(action) }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(model.runningAction != nil)
                        .help(action.help)
                }
            }
        }
        .padding(.top, Spacing.small)
    }

    /// Eyebrow line: `source · <compact ref>`. Since DataPoints items are now
    /// keyed by full URL, showing the raw `sourceRef` overflows the header, so
    /// prefer a short host (e.g. "venturebeat.com"). Legacy non-URL refs
    /// (numeric DataPoints ids, manual refs) are still shown verbatim.
    private func sourceLine(_ item: Item) -> String {
        var parts = [item.source]
        if let ref = compactSourceRef(item) { parts.append(ref) }
        var s = parts.joined(separator: " · ")
        if item.isArchived { s += " · archived" }
        return s
    }

    /// Full, untruncated source line for the hover tooltip.
    private func verboseSourceLine(_ item: Item) -> String {
        var s = item.source
        if let ref = item.sourceRef, !ref.isEmpty { s += " · \(ref)" }
        if item.isArchived { s += " · archived" }
        return s
    }

    private func compactSourceRef(_ item: Item) -> String? {
        if let host = host(from: item.url) ?? host(from: item.sourceRef) {
            return host
        }
        if let ref = item.sourceRef, !ref.isEmpty, !ref.contains("://") {
            return ref
        }
        return nil
    }

    /// Host of a URL string, minus a leading "www.". Returns nil for values
    /// that aren't URL-shaped (e.g. a bare numeric id).
    private func host(from string: String?) -> String? {
        guard let string, string.contains("://"),
              let host = URLComponents(string: string)?.host,
              !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    @ViewBuilder
    private func section<Content: View>(
        _ title: String,
        sendableText: String? = nil,
        item: Item? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack {
                Text(title)
                    .paneFont(.caption).bold()
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                if let sendableText, let item, !sendableText.isEmpty {
                    Button {
                        let kind: QuoteKind = app.hasCurrentDraft ? .appendToDraft : .draft
                        app.quoteAs(kind: kind, selection: sendableText, source: item.quoteSource)
                    } label: {
                        Label(
                            app.hasCurrentDraft ? "Append to Draft" : "New Draft",
                            systemImage: "arrow.right.doc.on.clipboard"
                        )
                        .paneFont(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help(app.hasCurrentDraft
                          ? "Append this section to the current draft"
                          : "Quote this section into a new draft")
                }
            }
            content()
        }
    }
}
