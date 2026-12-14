import SwiftUI
import DPUI

/// A draft in a window of its own (BLUESKY.md, "The draft is a document"), so macOS can
/// tile it beside the reader, in this app or in DataPoints. One window per draft:
/// opening a draft that already has a window brings that window forward.
///
/// The window edits through its own `DraftsModel`. A draft is never open in the Draft
/// pane and in a window at once: the pane lets go of it when the window opens.
struct DraftWindowView: View {
    static let sceneID = "draft"

    let draftID: String?
    @StateObject private var model: DraftsModel
    @EnvironmentObject private var app: AppState
    @Environment(\.controlActiveState) private var activeState

    init(draftID: String?, api: APIClient) {
        self.draftID = draftID
        _model = StateObject(wrappedValue: DraftsModel(api: api))
    }

    private var title: String {
        model.titleDraft.isEmpty ? "Untitled Draft" : model.titleDraft
    }

    var body: some View {
        Group {
            if draftID == nil {
                ContentUnavailableView(
                    "No draft",
                    systemImage: "doc.text",
                    description: Text("Choose File > New Draft Window to start one.")
                )
            } else {
                DraftEditorView(model: model)
            }
        }
        .background(WindowFrameAnchor(request: app.tileRequest, draftID: draftID).accessibilityHidden(true))
        .navigationTitle(title)
        .task(id: draftID) { await open() }
        .onChange(of: app.backendReady) { _, ready in
            if ready, case .error = model.editorState { model.select(draftID) }
        }
        .onChange(of: activeState) { _, state in
            if state == .key, let draftID { app.frontDraftWindowID = draftID }
        }
        .onDisappear {
            if model.isDirty { model.save() }
            if let draftID { app.draftWindowClosed(draftID) }
        }
    }

    private func open() async {
        guard let draftID else { return }
        await app.draftWindowOpened(draftID, model: model)
        model.select(draftID)
    }
}
