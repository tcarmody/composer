import SwiftUI
import DPUI

struct CollectionsView: View {
    @StateObject private var model: CollectionsModel
    @EnvironmentObject private var app: AppState

    init(api: APIClient) {
        _model = StateObject(wrappedValue: CollectionsModel(api: api))
    }

    var body: some View {
        NavigationSplitView {
            CollectionsListView(model: model)
                .fontPane(.list)
                .rememberSplitLayout("Composer.collections")
                .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        } detail: {
            CollectionDetailView(model: model)
                .fontPane(.editor)
        }
        // The list column is the section's list, not a sidebar; the window's
        // one sidebar button belongs to the mode sidebar (MainView).
        .toolbar(removing: .sidebarToggle)
        .searchable(text: $model.query, prompt: "Search collections")
        .focusedSceneValue(\.newItemAction, NewItemAction(title: "New Collection") {
            model.isCreating = true
        })
        .focusedSceneValue(\.refreshAction, RefreshAction {
            model.refreshList()
        })
        .onAppear { loadIfReady() }
        .onChange(of: app.backendReady) { _, ready in
            if ready { loadIfReady() }
        }
    }

    private func loadIfReady() {
        guard app.backendReady else { return }
        switch model.listState {
        case .idle, .error: model.refreshList()
        default: break
        }
    }
}
