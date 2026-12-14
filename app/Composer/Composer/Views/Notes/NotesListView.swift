import SwiftUI
import DPUI

struct NotesListView: View {
    @ObservedObject var model: NotesModel
    @Environment(\.composerDensity) private var density

    var body: some View {
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.create() } label: {
                        Label("New Note", systemImage: "square.and.pencil")
                    }
                    .help("New Note (⌘N)")
                    .accessibilityLabel("New Note")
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
        case .loaded(let notes):
            let filtered = model.filteredNotes(notes)
            if filtered.isEmpty {
                ContentUnavailableView(
                    model.query.isEmpty ? "No notes" : "No matches",
                    systemImage: "note.text",
                    description: Text(emptyMessage(allEmpty: notes.isEmpty))
                )
            } else {
                List(selection: Binding(
                    get: { model.selectedId },
                    set: { model.select($0) }
                )) {
                    ForEach(filtered) { note in
                        NoteRow(note: note, density: density).tag(note.id)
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
            return "No notes match \"\(model.query)\"."
        }
        return allEmpty ? "Create one to start writing." : "No notes match your search."
    }
}

private struct NoteRow: View {
    @Environment(\.composerTypeface) private var typeface
    let note: Note
    let density: ListDensity

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            Text(displayTitle)
                .paneTypeface(size: 13, weight: .medium)
                .lineLimit(1)
            if density.showSummaryPreview, !previewBody.isEmpty {
                Text(previewBody)
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Text(BackendDate.dateTime(note.updatedAt))
                .paneFont(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, density.verticalPadding)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(displayTitle)
    }

    private var displayTitle: String {
        if let t = note.title, !t.isEmpty { return t }
        let first = note.body.split(separator: "\n").first ?? ""
        let stripped = stripMarkdownPrefix(String(first))
        return stripped.isEmpty ? "Untitled note" : stripped
    }

    private var previewBody: String {
        let lines = note.body.split(separator: "\n")
        let skip = (note.title?.isEmpty == false) ? 0 : 1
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
