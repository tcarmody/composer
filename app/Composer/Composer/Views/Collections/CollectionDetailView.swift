import SwiftUI
import DPUI

struct CollectionDetailView: View {
    @ObservedObject var model: CollectionsModel
    @EnvironmentObject private var app: AppState
    @State private var pendingDelete: Collection?
    @State private var isCompiling = false

    var body: some View {
        Group {
            switch model.detailState {
            case .empty:
                ContentUnavailableView(
                    "Select a collection",
                    systemImage: "rectangle.stack",
                    description: Text("Pick a collection, or create a new one.")
                )
            case .loading:
                DelayedProgressView()
            case .error(let msg):
                ContentUnavailableView(
                    "Failed to load",
                    systemImage: "exclamationmark.triangle",
                    description: Text(msg)
                )
            case .loaded(let outline):
                outlineView(outline)
            }
        }
        .reloadIndicator(model.isDetailReloading)
        .confirmationDialog(
            "Delete this collection?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { c in
            Button("Delete", role: .destructive) {
                model.delete(c)
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { c in
            Text("\"\(c.name)\" and its ordering will be removed. Items and notes themselves are preserved.")
        }
        .toolbar { detailToolbar }
        .focusedSceneValue(\.deleteAction, currentDeleteAction)
    }

    private var currentDeleteAction: DeleteAction? {
        guard case .loaded(let outline) = model.detailState else { return nil }
        return DeleteAction(title: "Delete Collection…", isEnabled: true) {
            pendingDelete = outline.collection
        }
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        if case .loaded(let outline) = model.detailState {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Summaries only") { compile(full: false) }
                    Button("Include full content") { compile(full: true) }
                } label: {
                    Label("Compile to Draft", systemImage: "doc.text")
                }
                .disabled(isCompiling || outline.collection.memberCount == 0)
                .help("Compile this collection into a new draft")
                .accessibilityLabel("Compile to Draft")
            }
        }
    }

    @ViewBuilder
    private func outlineView(_ outline: Outline) -> some View {
        VStack(spacing: 0) {
            header(outline.collection)
            Divider()
            if outline.members.isEmpty {
                emptyState
            } else {
                membersList(outline.members)
            }
            Divider()
            InlineNoteComposer(onSubmit: { model.addInlineNote(body: $0) })
                .padding(Spacing.large)
        }
    }

    private func header(_ collection: Collection) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            Text(collection.name).paneFont(.title2).bold()
            if let desc = collection.description, !desc.isEmpty {
                Text(desc).paneFont(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: Spacing.medium) {
                Text("\(collection.memberCount) item\(collection.memberCount == 1 ? "" : "s")")
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                Menu {
                    ForEach(Publication.allCases, id: \.self) { p in
                        Button {
                            model.setPublication(p)
                        } label: {
                            if collection.defaultPublication == p {
                                Label(p.label, systemImage: "checkmark")
                            } else {
                                Text(p.label)
                            }
                        }
                    }
                } label: {
                    Text(collection.defaultPublication.map { "Drafts for \($0.label)" } ?? "Publication…")
                        .paneFont(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("The publication drafts compiled from this collection start with")
                .accessibilityLabel("Publication for compiled drafts")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.large)
    }

    private func compile(full: Bool) {
        isCompiling = true
        model.compileToDraft(includeFullContent: full) { draft in
            isCompiling = false
            app.openDraft(id: draft.id)
        }
    }

    private var emptyState: some View {
        // Greedy on purpose — see AskCitationsView. It sits between the header
        // and the inline composer, so without this the column collapses.
        ContentUnavailableView(
            "Empty collection",
            systemImage: "tray",
            description: Text("Add items from the Library, or compose an inline note below.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func membersList(_ members: [OutlineNode]) -> some View {
        List {
            ForEach(members) { node in
                OutlineNodeRow(node: node) {
                    model.removeMember(node)
                }
            }
            .onMove { from, to in
                model.reorder(from: from, to: to)
            }
        }
        .listStyle(.inset)
    }
}

private struct OutlineNodeRow: View {
    let node: OutlineNode
    let onRemove: () -> Void
    @EnvironmentObject private var app: AppState
    @Environment(\.composerTypeface) private var typeface

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.medium) {
            VStack(alignment: .leading, spacing: Spacing.xsmall) {
                Text(kindLabel)
                    .paneFont(.caption2).bold()
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                content
            }
            Spacer(minLength: 8)
            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove from collection")
            .accessibilityLabel("Remove from collection")
        }
        .padding(.vertical, Spacing.xsmall)
    }

    private var kindLabel: String {
        switch node.memberType {
        case .item:
            if let item = node.item, item.archived { return "Item · archived" }
            return "Item"
        case .note: return "Note"
        case .draft: return "Draft"
        }
    }

    @ViewBuilder
    private var content: some View {
        if node.memberType == .item, let item = node.item {
            VStack(alignment: .leading, spacing: Spacing.xsmall) {
                Text(item.title ?? "(untitled)")
                    .paneTypeface(size: 13, weight: .medium)
                if let summary = item.summary, !summary.isEmpty {
                    Text(summary)
                        .paneFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        } else if node.memberType == .note, let note = node.note {
            VStack(alignment: .leading, spacing: Spacing.xsmall) {
                if let title = note.title, !title.isEmpty {
                    Text(title).paneTypeface(size: 13, weight: .medium)
                }
                RichContentView(content: note.body, hasCurrentDraft: app.hasCurrentDraft)
            }
        } else {
            Text("Unknown member").paneFont(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct InlineNoteComposer: View {
    let onSubmit: (String) -> Void
    @State private var text: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            Text("Add inline note")
                .paneFont(.caption).bold()
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            TextEditor(text: $text)
                .paneFont(.body)
                .frame(minHeight: 60, maxHeight: 100)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack {
                Text("⌘-Return to submit")
                    .paneFont(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add note") { submit() }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSubmit(trimmed)
        text = ""
    }
}
