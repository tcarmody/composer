import SwiftUI
import DPUI

struct DraftsListView: View {
    @ObservedObject var model: DraftsModel
    @EnvironmentObject private var app: AppState
    @Environment(\.composerDensity) private var density

    var body: some View {
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.create() } label: {
                        Label("New Draft", systemImage: "square.and.pencil")
                    }
                    .help("New Draft (⌘N)")
                    .accessibilityLabel("New Draft")
                }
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
        case .loaded(let drafts):
            let filtered = model.filteredDrafts(drafts)
            if filtered.isEmpty {
                ContentUnavailableView(
                    model.query.isEmpty ? "No drafts" : "No matches",
                    systemImage: "doc.text",
                    description: Text(emptyMessage(allEmpty: drafts.isEmpty))
                )
            } else {
                List(selection: Binding(
                    get: { model.selectedId },
                    set: { model.select($0) }
                )) {
                    ForEach(filtered) { draft in
                        DraftRow(draft: draft, density: density,
                                 isInWindow: app.draftWindowIDs.contains(draft.id)).tag(draft.id)
                    }
                }
                .listStyle(.inset)
                .composerSurface(.list)
                .reloadIndicator(model.isListReloading)
            }
        }
    }

    private func emptyMessage(allEmpty: Bool) -> String {
        if !model.query.isEmpty {
            return "No drafts match \"\(model.query)\"."
        }
        return allEmpty ? "Start one to write long-form." : "No drafts match your search."
    }
}

private struct DraftRow: View {
    @Environment(\.composerTypeface) private var typeface
    let draft: Draft
    let density: ListDensity
    /// Open in a window of its own; choosing it brings that window forward.
    var isInWindow = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            HStack(spacing: Spacing.small) {
                Text(displayTitle)
                    .paneTypeface(size: 13, weight: .medium)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isInWindow {
                    Image(systemName: "macwindow")
                        .paneFont(.caption)
                        .foregroundStyle(.secondary)
                        .help("Open in its own window")
                }
                StatusBadge(status: draft.status)
            }
            if density.showSummaryPreview, !previewBody.isEmpty {
                Text(previewBody)
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Text(BackendDate.dateTime(draft.updatedAt))
                .paneFont(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, density.verticalPadding)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(displayTitle), \(draft.status.label)\(isInWindow ? ", open in its own window" : "")")
    }

    private var displayTitle: String {
        if let t = draft.title, !t.isEmpty { return t }
        let first = draft.body.split(separator: "\n").first ?? ""
        let stripped = stripMarkdownPrefix(String(first))
        return stripped.isEmpty ? "Untitled draft" : stripped
    }

    private var previewBody: String {
        let lines = draft.body.split(separator: "\n")
        let skip = (draft.title?.isEmpty == false) ? 0 : 1
        return lines.dropFirst(skip).first.map { stripMarkdownPrefix(String($0)) } ?? ""
    }

    private func stripMarkdownPrefix(_ line: String) -> String {
        var s = line
        for prefix in ["### ", "## ", "# ", "> ", "- ", "* "] {
            if s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)); break }
        }
        return s.trimmingCharacters(in: .whitespaces)
    }
}

private struct StatusBadge: View {
    @Environment(\.colorScheme) private var scheme
    let status: DraftStatus

    var body: some View {
        Text(status.label)
            .paneFont(.caption2, weight: .semibold)
            .padding(.horizontal, Spacing.small)
            .padding(.vertical, Spacing.tight)
            .background(tone.fill(scheme), in: Capsule())
            .foregroundStyle(tone.accent)
    }

    private var tone: StatusTone {
        switch status {
        case .wip: return .caution
        case .final: return .positive
        }
    }
}
