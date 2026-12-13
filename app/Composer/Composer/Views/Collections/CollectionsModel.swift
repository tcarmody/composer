import Foundation
import SwiftUI

@MainActor
final class CollectionsModel: ObservableObject {
    enum ListState {
        case idle
        case loading
        case loaded([Collection])
        case error(String)
    }

    enum DetailState {
        case empty
        case loading
        case loaded(Outline)
        case error(String)
    }

    @Published var listState: ListState = .idle
    @Published var detailState: DetailState = .empty
    /// A load running over content that's already displayed. Views overlay a
    /// delayed indicator rather than blanking the pane.
    @Published private(set) var isListReloading = false
    @Published private(set) var isDetailReloading = false
    @Published var selectedId: String?
    @Published var query: String = ""
    @Published var isCreating: Bool = false

    private let api: APIClient

    init(api: APIClient) {
        self.api = api
    }

    /// Keep what's already loaded on screen and flag the reload, rather than
    /// dropping to `.loading` and blanking the pane mid-browse.
    private func beginListLoad() {
        if case .loaded = listState { isListReloading = true } else { listState = .loading }
    }

    private func beginDetailLoad() {
        if case .loaded = detailState { isDetailReloading = true } else { detailState = .loading }
    }

    func refreshList() {
        Task { [weak self] in
            guard let self else { return }
            self.beginListLoad()
            do {
                let collections = try await self.api.listCollections()
                self.listState = .loaded(collections)
            } catch {
                self.listState = .error(error.localizedDescription)
            }
            self.isListReloading = false
        }
    }

    func select(_ id: String?) {
        selectedId = id
        guard let id else {
            detailState = .empty
            return
        }
        loadDetail(id: id)
    }

    func loadDetail(id: String) {
        Task { [weak self] in
            guard let self else { return }
            self.beginDetailLoad()
            do {
                let outline = try await self.api.getCollection(id: id)
                self.detailState = .loaded(outline)
            } catch {
                self.detailState = .error(error.localizedDescription)
            }
            self.isDetailReloading = false
        }
    }

    func create(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let created = try await self.api.createCollection(name: trimmed)
                self.refreshList()
                self.select(created.id)
            } catch {
                self.listState = .error(error.localizedDescription)
            }
        }
    }

    func delete(_ collection: Collection) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.deleteCollection(id: collection.id)
                self.selectedId = nil
                self.detailState = .empty
                self.refreshList()
            } catch {
                self.detailState = .error(error.localizedDescription)
            }
        }
    }

    func removeMember(_ node: OutlineNode) {
        guard let id = selectedId else { return }
        applyOptimisticRemove(node)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.removeCollectionMember(
                    id: id, memberType: node.memberType, memberId: node.memberId)
                self.loadDetail(id: id)
                self.refreshList()
            } catch {
                self.detailState = .error(error.localizedDescription)
            }
        }
    }

    func reorder(from source: IndexSet, to destination: Int) {
        guard case .loaded(var outline) = detailState,
              let id = selectedId else { return }
        var next = outline.members
        next.move(fromOffsets: source, toOffset: destination)
        outline = Outline(collection: outline.collection, members: next)
        detailState = .loaded(outline)

        let ordered = next.map { ($0.memberType, $0.memberId) }
        Task { [weak self] in
            guard let self else { return }
            do {
                let updated = try await self.api.reorderCollection(id: id, members: ordered)
                self.detailState = .loaded(updated)
            } catch {
                self.loadDetail(id: id)
            }
        }
    }

    func compileToDraft(includeFullContent: Bool, onSuccess: @escaping (Draft) -> Void) {
        guard let id = selectedId else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let draft = try await self.api.compileCollection(
                    id: id, includeFullContent: includeFullContent
                )
                onSuccess(draft)
            } catch {
                self.detailState = .error(error.localizedDescription)
            }
        }
    }

    /// The publication drafts compiled from this collection start with.
    func setPublication(_ publication: Publication) {
        guard let id = selectedId else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.api.setCollectionPublication(id: id, publication: publication)
                self.loadDetail(id: id)
            } catch {
                self.detailState = .error(error.localizedDescription)
            }
        }
    }

    func filteredCollections(_ collections: [Collection]) -> [Collection] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return collections }
        return collections.filter { c in
            if c.name.lowercased().contains(q) { return true }
            if let d = c.description?.lowercased(), d.contains(q) { return true }
            return false
        }
    }

    func addInlineNote(body: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let id = selectedId else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let updated = try await self.api.createInlineNote(collectionId: id, body: trimmed)
                self.detailState = .loaded(updated)
                self.refreshList()
            } catch {
                self.detailState = .error(error.localizedDescription)
            }
        }
    }

    private func applyOptimisticRemove(_ node: OutlineNode) {
        guard case .loaded(let outline) = detailState else { return }
        let remaining = outline.members.filter { $0.id != node.id }
        detailState = .loaded(Outline(collection: outline.collection, members: remaining))
    }
}
