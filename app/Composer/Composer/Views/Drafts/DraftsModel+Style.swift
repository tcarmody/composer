import Foundation

/// The style check on the draft being edited.
///
/// The backend checks the saved draft, so a check saves first. The mechanical fixes arrive at
/// once and the reading passes' flags follow. Decisions go to the backend, which keeps the check;
/// **Apply** has it write the accepted changes into the draft, and the editor reloads from what
/// it saved. Editing the draft after a check makes it stale: its positions no longer fit, so it
/// can't be applied until it is run again.
extension DraftsModel {
    var isStyleIdle: Bool {
        if case .idle = stylePhase { return true } else { return false }
    }

    /// The draft has changed since the check read it.
    var isStyleStale: Bool {
        guard let checked = styleCheckedMarkdown else { return false }
        return editorState.currentMarkdown != checked || (styleCheck?.stale ?? false)
    }

    /// Change which publication the draft is for. Unsaved edits are saved with it, and a style
    /// check made for the old publication is closed: the next one reads against the new guide.
    func setPublication(_ publication: Publication) {
        guard case .editing(let draft, _, _) = editorState, draft.publication != publication else { return }
        autosaveTask?.cancel()
        Task { [weak self] in
            guard let self else { return }
            if self.isDirty { await self.saveNow() }
            guard case .editing(let saved, let attributed, let markdown) = self.editorState else { return }
            do {
                let updated = try await self.api.patchDraft(id: saved.id, publication: publication)
                self.editorState = .editing(updated, attributed, markdown)
                if !self.isStyleIdle { self.cancelStyleCheck() }
                self.refreshList()
                if self.isReadyPanelOpen, !self.isReadinessChecking { self.refreshReadiness() }
            } catch {
                self.styleNotice = error.localizedDescription
            }
        }
    }

    func loadStylePlans() {
        Task { [weak self] in
            guard let self else { return }
            self.stylePlans = try? await self.api.stylePlans()
        }
    }

    /// Check the draft's style. The backend resumes the draft's last check, decisions and all,
    /// if the draft hasn't changed since; `fresh` starts over (Check again).
    func startStyleCheck(plan: String? = nil, fresh: Bool = false) {
        guard case .editing = editorState else { return }
        styleTask?.cancel()
        stylePhase = .starting
        styleCheck = nil
        styleNotice = nil
        styleNotApplied = []
        proofread()
        if stylePlans == nil { loadStylePlans() }
        styleTask = Task { [weak self] in
            guard let self else { return }
            // The check reads the saved body, so unsaved edits go first.
            if self.isDirty { await self.saveNow() }
            guard case .editing(let draft, _, let markdown) = self.editorState else { return }
            self.styleCheckedMarkdown = markdown
            do {
                for try await event in self.api.streamStyleCheck(draftId: draft.id, plan: plan, fresh: fresh) {
                    if Task.isCancelled { return }
                    self.handleStyleEvent(event)
                }
                if Task.isCancelled { return }
                if self.styleCheck?.isWorking ?? false { await self.followStyleCheck() }
            } catch is CancellationError {
                return
            } catch let error as APIError {
                self.stylePhase = .error(error.styleMessage)
            } catch {
                self.stylePhase = .error(error.localizedDescription)
            }
        }
    }

    func cancelStyleCheck() {
        styleTask?.cancel()
        styleTask = nil
        stylePhase = .idle
        styleCheck = nil
        styleNotice = nil
        styleNotApplied = []
        styleBusy = false
        styleCheckedMarkdown = nil
        // The Ready panel shows the proofreader's findings too
        if !isReadyPanelOpen {
            proofIssues = []
            proofChecked = false
        }
    }

    private func handleStyleEvent(_ event: StyleStreamEvent) {
        switch event {
        case .started(let check), .done(let check):
            styleCheck = check
            stylePhase = .ready
        case .progress(let progress):
            styleCheck?.reading = progress.reading
            styleCheck?.rewriting = progress.rewriting
            styleCheck?.version = progress.version
        }
    }

    /// Ask after the check until the background work (a section rewrite, or a stream that
    /// ended early) is done.
    private func followStyleCheck() async {
        guard let draftId = styleCheck?.draftId else { return }
        while !Task.isCancelled, styleCheck?.isWorking ?? false {
            try? await Task.sleep(for: .milliseconds(1500))
            if Task.isCancelled { return }
            if let fresh = try? await api.getStyleCheck(draftId: draftId) {
                styleCheck = fresh
            }
        }
    }

    // MARK: - Decisions

    private func styleRequest(_ work: @escaping (String) async throws -> StyleCheck) {
        guard let draftId = styleCheck?.draftId, !styleBusy else { return }
        styleBusy = true
        styleNotice = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                self.styleCheck = try await work(draftId)
            } catch let error as APIError {
                self.styleNotice = error.styleMessage
            } catch {
                self.styleNotice = error.localizedDescription
            }
            self.styleBusy = false
        }
    }

    func decideStyleFlag(_ flag: StyleFlag, _ action: StyleFlagAction,
                         text: String? = nil, complaint: String? = nil) {
        styleRequest { [api] draftId in
            try await api.decideStyleFlag(draftId: draftId, flagId: flag.id, action: action,
                                          text: text, complaint: complaint)
        }
    }

    func toggleStyleFix(_ fix: StyleFix) {
        styleRequest { [api] draftId in
            try await api.revertStyleFix(draftId: draftId, fixId: fix.id, reverted: !fix.reverted)
        }
    }

    func rewriteStyleSections() {
        guard let draftId = styleCheck?.draftId, !styleBusy else { return }
        styleBusy = true
        styleNotice = nil
        styleTask?.cancel()
        styleTask = Task { [weak self] in
            guard let self else { return }
            do {
                self.styleCheck = try await self.api.rewriteStyleSections(draftId: draftId)
                self.styleBusy = false
                await self.followStyleCheck()
            } catch let error as APIError {
                self.styleNotice = error.styleMessage
                self.styleBusy = false
            } catch {
                self.styleNotice = error.localizedDescription
                self.styleBusy = false
            }
        }
    }

    /// Write the accepted changes and the fixes into the draft, then show what was saved.
    func applyStyleCheck() {
        guard let draftId = styleCheck?.draftId, !styleBusy else { return }
        if isStyleStale {
            styleNotice = "The draft has changed since it was checked. Run the check again."
            return
        }
        styleBusy = true
        styleNotice = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.api.applyStyleCheck(draftId: draftId)
                self.loadIntoEditor(result.draft)
                self.proofread()
                self.styleNotApplied = result.notApplied
                self.styleCheckedMarkdown = nil
                self.styleCheck = try? await self.api.getStyleCheck(draftId: draftId)
                self.styleNotice = result.notApplied.isEmpty
                    ? "Applied. The draft now holds the accepted changes."
                    : "Applied, except the changes listed below: make those by hand."
            } catch let error as APIError {
                self.styleNotice = error.styleMessage
            } catch {
                self.styleNotice = error.localizedDescription
            }
            self.styleBusy = false
        }
    }

    // MARK: - Spelling and grammar

    /// Check the editor's text for typos, grammar, and the marks a bad splice leaves (a doubled
    /// word, a stray space, doubled punctuation). Runs in the app; see Proofreader.
    func proofread() {
        proofIssues = Proofreader.check(editorAttributed.string)
            .filter { !proofIgnored.contains(Self.proofKey($0)) }
        proofChecked = true
    }

    /// Leave this finding out of later checks. A spelling is ignored everywhere in the draft.
    func ignoreProofIssue(_ issue: ProofIssue) {
        proofIgnored.insert(Self.proofKey(issue))
        if issue.kind == .spelling { Proofreader.ignore(issue.found) }
        proofIssues.removeAll { Self.proofKey($0) == Self.proofKey(issue) }
    }

    private static func proofKey(_ issue: ProofIssue) -> String {
        "\(issue.kind.rawValue):\(issue.found)"
    }
}
