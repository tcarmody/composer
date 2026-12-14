import SwiftUI
import DPUI

/// A draft's earlier versions, as a snapshot-restore sheet (MACUX.md, "Sheets, panels, alerts"):
/// the versions down the left, newest first; the chosen one beside the text as it stands now;
/// Restore as the primary action and Cancel on Esc. A version is the text as it was just before
/// a change, so each row says what replaced it. Restoring keeps the text it replaces as a version
/// too, so a restore can be undone from here the same way.
struct DraftHistorySheet: View {
    @ObservedObject var model: DraftsModel
    let draftId: String
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case loading
        case loaded([DraftRevisionSummary])
        case error(String)
    }

    @State private var phase: Phase = .loading
    @State private var selectedId: Int?
    @State private var selected: DraftRevision?
    @State private var loadingText = false
    @State private var restoring = false
    @State private var restoreError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                list
                    .frame(width: 260)
                Divider()
                comparison
            }
            Divider()
            footer
        }
        .frame(minWidth: 860, idealWidth: 980, minHeight: 520, idealHeight: 640)
        .fontPane(.editor)
        .task { await load() }
        .onChange(of: selectedId) { _, id in
            Task { await loadText(id) }
        }
    }

    // MARK: - List

    @ViewBuilder
    private var list: some View {
        switch phase {
        case .loading:
            DelayedProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .error(let message):
            ContentUnavailableView(
                "Couldn't load the history",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        case .loaded(let revisions) where revisions.isEmpty:
            ContentUnavailableView(
                "No earlier versions",
                systemImage: "clock",
                description: Text("Versions are kept as the draft changes.")
            )
        case .loaded(let revisions):
            List(revisions, selection: $selectedId) { revision in
                VStack(alignment: .leading, spacing: Spacing.tight) {
                    Text(BackendDate.dateTime(revision.createdAt))
                        .paneFont(.body)
                    Text(revision.origin.replacedBy)
                        .paneFont(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(revision.wordCount) words")
                        .paneFont(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, Spacing.tight)
                .tag(revision.id)
                .accessibilityElement(children: .combine)
            }
            .listStyle(.sidebar)
        }
    }

    // MARK: - Comparison

    @ViewBuilder
    private var comparison: some View {
        if let selected {
            HStack(spacing: 0) {
                column(
                    heading: "Version from \(BackendDate.dateTime(selected.createdAt))",
                    title: selected.title,
                    text: selected.body
                )
                Divider()
                column(
                    heading: "Current",
                    title: model.titleDraft.isEmpty ? nil : model.titleDraft,
                    text: model.currentMarkdown
                )
            }
            .overlay { if loadingText { DelayedProgressView() } }
        } else if loadingText {
            DelayedProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "Choose a version",
                systemImage: "sidebar.left",
                description: Text("It appears here beside the draft as it is now.")
            )
        }
    }

    private func column(heading: String, title: String?, text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(heading)
                .paneFont(.headline)
                .padding(Spacing.medium)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.small) {
                    if let title, !title.isEmpty {
                        Text(title).paneFont(.headline)
                    }
                    Text(text.isEmpty ? "(empty)" : text)
                        .paneFont(.body)
                        .foregroundStyle(text.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(Spacing.medium)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: Spacing.medium) {
            if let restoreError {
                Label(restoreError, systemImage: "exclamationmark.triangle")
                    .paneFont(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else {
                Text("Restoring keeps the current text as a version, so it can be undone.")
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Restore This Version") { Task { await restore() } }
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil || restoring || loadingText)
        }
        .padding(Spacing.medium)
    }

    // MARK: - Loading and restoring

    private func load() async {
        do {
            let response = try await model.api.listDraftRevisions(id: draftId)
            phase = .loaded(response.revisions)
            selectedId = response.revisions.first?.id
        } catch {
            phase = .error(error.localizedDescription)
        }
    }

    private func loadText(_ id: Int?) async {
        guard let id else {
            selected = nil
            return
        }
        loadingText = true
        defer { loadingText = false }
        do {
            let revision = try await model.api.getDraftRevision(draftId: draftId, revisionId: id)
            // Another row may have been chosen while this one loaded
            if selectedId == id { selected = revision }
        } catch {
            restoreError = error.localizedDescription
        }
    }

    private func restore() async {
        guard case .loaded(let revisions) = phase,
              let selected,
              let summary = revisions.first(where: { $0.id == selected.id }) else { return }
        restoring = true
        restoreError = nil
        defer { restoring = false }
        do {
            try await model.restore(summary)
            dismiss()
        } catch {
            restoreError = error.localizedDescription
        }
    }
}
