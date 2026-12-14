import AppKit
import SwiftUI
import DPUI

struct ItemListView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.composerDensity) private var density
    @State private var pendingDelete: ItemSummary?
    @State private var showDeleteConfirm = false

    var body: some View {
        content
            .confirmationDialog(
                "Delete this item?",
                isPresented: $showDeleteConfirm,
                presenting: pendingDelete
            ) { item in
                Button("Delete", role: .destructive) { model.delete(id: item.id) }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text("\"\(item.title)\" will be permanently removed.")
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.listState {
        case .idle, .loading:
            DelayedProgressView()
        case .error(let msg):
            Text("Failed to load: \(msg)")
                .paneFont(.caption)
                .foregroundStyle(.red)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        case .loaded(let response):
            if response.items.isEmpty {
                ContentUnavailableView(
                    model.query.isEmpty ? "No items" : "No matches",
                    systemImage: "tray",
                    description: Text(emptyMessage)
                )
            } else {
                List(selection: Binding(
                    get: { model.selectedId },
                    set: { model.select($0) }
                )) {
                    Section {
                        ForEach(response.items) { item in
                            ItemRowView(item: item, density: density)
                                .tag(item.id)
                                .contextMenu { rowMenu(for: item) }
                        }
                    } header: {
                        Text("\(response.total) item\(response.total == 1 ? "" : "s")")
                            .paneFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
                .composerSurface(.list)
                .reloadIndicator(model.isListReloading)
            }
        }
    }

    @ViewBuilder
    private func rowMenu(for item: ItemSummary) -> some View {
        let busy = model.runningAction != nil
        Button {
            model.refreshFromSource(id: item.id)
        } label: {
            Label("Refresh from source", systemImage: "arrow.clockwise")
        }
        .disabled(busy)

        Button {
            model.fetchContent(id: item.id)
        } label: {
            Label("Fetch full content", systemImage: "doc.text.magnifyingglass")
        }
        .disabled(busy)

        Button {
            model.summarize(id: item.id)
        } label: {
            Label("Summarize", systemImage: FeatureSymbol.summarize)
        }
        .disabled(busy)

        Divider()

        Button {
            model.toggleArchive(id: item.id, isArchived: item.isArchived)
        } label: {
            Label(
                item.isArchived ? "Unarchive" : "Archive",
                systemImage: item.isArchived ? "tray.and.arrow.up" : "archivebox"
            )
        }

        if let url = item.url, !url.isEmpty, let parsed = URL(string: url) {
            Button {
                NSWorkspace.shared.open(parsed)
            } label: {
                Label("Open in browser", systemImage: "safari")
            }
            Button {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(url, forType: .string)
            } label: {
                Label("Copy link", systemImage: "link")
            }
        }

        Divider()

        Button(role: .destructive) {
            pendingDelete = item
            showDeleteConfirm = true
        } label: {
            Label("Delete…", systemImage: "trash")
        }
        .disabled(busy)
    }

    private var emptyMessage: String {
        if !model.query.isEmpty {
            return "No items match \"\(model.query)\"."
        }
        return model.showArchived
            ? "No archived items."
            : "Promote something from DataPoints to see it here."
    }
}

private struct ItemRowView: View {
    @Environment(\.composerTypeface) private var typeface
    let item: ItemSummary
    let density: ListDensity

    var body: some View {
        // The shared row anatomy (datapoints-common docs/UI-LANGUAGE.md and
        // BLUESKY.md): the publisher's favicon in its own column, the title
        // with the date at the trailing edge, then origin with glyphs for
        // what exists, then the preview.
        HStack(alignment: .top, spacing: Spacing.small) {
            FaviconView(pageURL: item.url, size: 16)
                .frame(width: 16, height: 18)
            VStack(alignment: .leading, spacing: density == .compact ? 2 : Spacing.xsmall) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                    Text(item.title)
                        .paneTypeface(size: 13, weight: .semibold)
                        .foregroundStyle(item.isArchived ? .secondary : .primary)
                        .lineLimit(density == .compact ? 1 : 2)
                    Spacer(minLength: 0)
                    Text(BackendDate.shortDate(item.publishedAt ?? item.promotedAt))
                        .paneFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                HStack(spacing: Spacing.xsmall) {
                    Text(item.originLabel).lineLimit(1)
                    Spacer(minLength: Spacing.xsmall)
                    if item.summary?.isEmpty == false {
                        Image(systemName: FeatureSymbol.summarize).help("Summary available")
                    }
                    if item.isArchived {
                        Image(systemName: "archivebox").help("Archived")
                    }
                }
                .paneFont(.caption)
                .foregroundStyle(.secondary)
                if density.showSummaryPreview, let summary = item.summary, !summary.isEmpty {
                    Text(summary)
                        .paneFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, density.verticalPadding)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
    }

    private var accessibilityDescription: String {
        var parts: [String] = [item.title, item.originLabel,
                               BackendDate.shortDate(item.publishedAt ?? item.promotedAt)]
        if item.summary?.isEmpty == false { parts.append("summary available") }
        if item.isArchived { parts.append("archived") }
        return parts.joined(separator: ", ")
    }
}
