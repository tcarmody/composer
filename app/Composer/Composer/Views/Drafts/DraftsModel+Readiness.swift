import Foundation

enum ReadinessPhase: Equatable {
    case idle
    case loading
    /// Fact-checking: `total` once the claims are known
    case checking(total: Int?, done: Int)
    case shown
    case error(String)
}

/// The Ready panel: one list of what's still open before the draft is published.
///
/// The backend keeps the last whole-draft fact-check and reports its open claims and what
/// wasn't checked; the proofreader runs here. **Check** saves, then has the backend run the
/// fact-check again only if the draft changed since the last one.
extension DraftsModel {
    var isReadyPanelOpen: Bool { readinessPhase != .idle }

    var isReadinessChecking: Bool {
        if case .checking = readinessPhase { return true } else { return false }
    }

    func openReadiness() {
        guard case .editing = editorState else { return }
        if !isReadyPanelOpen { readinessPhase = .loading }
        proofread()
        refreshReadiness()
    }

    func closeReadiness() {
        readinessTask?.cancel()
        readinessTask = nil
        readinessPhase = .idle
        readiness = nil
        if isStyleIdle { proofIssues = []; proofChecked = false }
    }

    /// Ask what's open, from the checks already run.
    func refreshReadiness() {
        guard case .editing(let draft, _, _) = editorState else { return }
        readinessTask?.cancel()
        readinessTask = Task { [weak self] in
            guard let self else { return }
            do {
                let r = try await self.api.readiness(draftId: draft.id)
                if Task.isCancelled { return }
                self.readiness = r
                self.readinessPhase = .shown
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                self.readinessPhase = .error(error.localizedDescription)
            }
        }
    }

    /// Save, then run whatever check is missing or out of date.
    func runReadiness() {
        guard case .editing = editorState else { return }
        readinessTask?.cancel()
        readinessPhase = .checking(total: nil, done: 0)
        proofread()
        readinessTask = Task { [weak self] in
            guard let self else { return }
            if self.isDirty { await self.saveNow() }
            guard case .editing(let draft, _, _) = self.editorState else { return }
            do {
                for try await event in self.api.streamReadiness(draftId: draft.id) {
                    if Task.isCancelled { return }
                    switch event {
                    case .extracted(let count):
                        self.readinessPhase = .checking(total: count, done: 0)
                    case .checked:
                        if case .checking(let total, let done) = self.readinessPhase {
                            self.readinessPhase = .checking(total: total, done: done + 1)
                        }
                    case .readiness(let r):
                        self.readiness = r
                        self.readinessPhase = .shown
                    case .error(let message):
                        self.readinessPhase = .error(message)
                        return
                    }
                }
                if Task.isCancelled { return }
                if self.isReadinessChecking { self.readinessPhase = .shown }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                self.readinessPhase = .error(error.localizedDescription)
            }
        }
    }

    func setReadinessIssue(_ issue: ReadinessIssue, dismissed: Bool) {
        guard case .editing(let draft, _, _) = editorState else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                self.readiness = try await self.api.dismissReadinessIssue(
                    draftId: draft.id, claimId: issue.claimId, dismissed: dismissed)
            } catch {
                self.readinessPhase = .error(error.localizedDescription)
            }
        }
    }
}
