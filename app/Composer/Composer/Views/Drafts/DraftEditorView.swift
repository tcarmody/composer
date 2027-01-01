import AppKit
import SwiftUI
import UniformTypeIdentifiers
import DPUI

struct DraftEditorView: View {
    @ObservedObject var model: DraftsModel
    var isCompact: Bool = false
    @EnvironmentObject private var app: AppState
    @StateObject private var commands = RichTextCommandsHolder()
    @State private var showLinkSheet = false
    @State private var linkURLDraft = ""
    @State private var showSourcesPopover = false

    /// In the Draft panel beside another tab the whole editor is a side
    /// panel; in the Drafts tab it's the editor pane.
    private var editorPane: FontPane { isCompact ? .sidePanel : .editor }

    var body: some View {
        Group {
            switch model.editorState {
            case .empty:
                ContentUnavailableView(
                    "Select a draft",
                    systemImage: "doc.text",
                    description: Text("Pick a draft from the list, or start a new one.")
                )
                .fontPane(editorPane)
            case .loading:
                DelayedProgressView()
            case .error(let msg):
                ContentUnavailableView(
                    "Failed to load",
                    systemImage: "exclamationmark.triangle",
                    description: Text(msg)
                )
                .fontPane(editorPane)
            case .editing(let draft, _, _):
                editor(draft: draft)
                    .sheet(isPresented: $showLinkSheet) { linkSheet }
                    .sheet(isPresented: Binding(
                        get: { isAssistSheetVisible },
                        set: { if !$0 { model.dismissAssist() } }
                    )) { assistSheet }
                    .sheet(isPresented: Binding(
                        get: { model.historyDraftId == draft.id },
                        set: { if !$0 { model.historyDraftId = nil } }
                    )) {
                        DraftHistorySheet(model: model, draftId: draft.id)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .composerSurface(.reading)
        .reloadIndicator(model.isEditorReloading)
        .confirmationDialog(
            "Delete this draft?",
            isPresented: Binding(
                get: { model.pendingDelete != nil },
                set: { if !$0 { model.pendingDelete = nil } }
            ),
            presenting: model.pendingDelete
        ) { draft in
            Button("Delete", role: .destructive) {
                model.delete(draft)
                model.pendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                model.pendingDelete = nil
            }
        } message: { _ in
            Text("The draft will be removed permanently.")
        }
        .confirmationDialog(
            "Replace the Google Doc's text?",
            isPresented: Binding(
                get: { if case .confirmReplace = model.googleDocsPhase { return true } else { return false } },
                set: { if !$0, case .confirmReplace = model.googleDocsPhase { model.cancelGoogleDocs() } }
            )
        ) {
            Button("Replace") { model.sendToGoogleDocs(replace: true) }
            if case .confirmReplace(let url) = model.googleDocsPhase, url != nil {
                Button("Open the Doc Instead") {
                    model.openGoogleDoc(url)
                    model.cancelGoogleDocs()
                }
            }
            Button("Cancel", role: .cancel) { model.cancelGoogleDocs() }
        } message: {
            Text("This draft is already in Google Docs. Replacing puts this version in its place; edits made in the Doc are lost, though Docs' version history keeps them.")
        }
        .alert(
            "Couldn't send to Google Docs",
            isPresented: Binding(
                get: { if case .error = model.googleDocsPhase { return true } else { return false } },
                set: { if !$0 { model.cancelGoogleDocs() } }
            )
        ) {
            Button("OK", role: .cancel) { model.cancelGoogleDocs() }
        } message: {
            if case .error(let message) = model.googleDocsPhase { Text(message) }
        }
        .focusedSceneValue(\.saveAction, currentSaveAction)
        .focusedSceneValue(\.deleteAction, currentDeleteAction)
        .focusedSceneValue(\.formatAction, currentFormatAction)
        .focusedSceneValue(\.toolsAction, currentToolsAction)
        .focusedSceneValue(\.shareAction, currentShareAction)
        .toolbar { editorToolbar }
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        if !isCompact, case .editing(let draft, _, _) = model.editorState {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(DraftAssistAction.allCases, id: \.self) { action in
                        Button(action.label) { runAssist(action) }
                    }
                } label: {
                    Label("Assist", systemImage: FeatureSymbol.assist)
                }
                .help("AI Assist actions")
                .accessibilityLabel("AI Assist actions")
            }
            // Ready, Fact-check and Style share one Check menu, and History
            // and Export sit under More, so the default toolbar stays at three
            // items (MACUX.md: ~5–7 before it stops being scannable). Fact-check,
            // Style and History are also in the Tools menu.
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(model.isReadyPanelOpen ? "Hide Ready to Publish" : "Ready to Publish?") {
                        if model.isReadyPanelOpen { model.closeReadiness() } else { model.openReadiness() }
                    }
                    Divider()
                    Button("Fact-check Selection") { runFactCheck(useSelection: true) }
                        .disabled(!hasSelection)
                    Button("Fact-check Entire Draft") { runFactCheck(useSelection: false) }
                    Divider()
                    Button("Check Style") { model.startStyleCheck() }
                } label: {
                    Label("Check", systemImage: "checkmark.seal")
                }
                .help("Ready to publish, fact-check, and style check")
                .accessibilityLabel("Check draft")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("History…") { model.showHistory() }
                    Divider()
                    Menu("Export") {
                        Button("Markdown (.md)…") { exportMarkdown(draft: draft) }
                        Button("HTML (.html)…") { exportHTML(draft: draft) }
                        Button("Copy HTML to Clipboard") { copyHTML(draft: draft) }
                        Divider()
                        googleDocsButtons(draft: draft)
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .help("History and export")
                .accessibilityLabel("More draft actions")
            }
        }
    }

    private var currentSaveAction: SaveAction? {
        guard case .editing = model.editorState else { return nil }
        return SaveAction(isEnabled: model.isDirty) { model.save() }
    }

    private var currentDeleteAction: DeleteAction? {
        guard case .editing(let draft, _, _) = model.editorState else { return nil }
        return DeleteAction(title: "Delete Draft…", isEnabled: true) {
            model.requestDelete(draft)
        }
    }

    private var currentFormatAction: FormatAction? {
        guard case .editing = model.editorState else { return nil }
        return FormatAction(
            smartQuotes: { scope in applySmartQuotes(scope: scope) },
            hasSelection: hasSelection
        )
    }

    private var currentToolsAction: ToolsAction? {
        guard case .editing = model.editorState else { return nil }
        return ToolsAction(
            runAssist: { action in runAssist(action) },
            runFactCheck: { scope in runFactCheck(useSelection: scope == .selection) },
            runStyleCheck: { model.startStyleCheck() },
            showHistory: { model.showHistory() },
            hasSelection: hasSelection
        )
    }

    private var currentShareAction: ShareAction? {
        guard case .editing(let draft, _, _) = model.editorState else { return nil }
        return ShareAction { fmt in
            switch fmt {
            case .markdown: exportMarkdown(draft: draft)
            case .html: exportHTML(draft: draft)
            case .copyHTML: copyHTML(draft: draft)
            }
        }
    }

    private var isAssistSheetVisible: Bool {
        switch model.assistState {
        case .idle: return false
        default: return true
        }
    }

    private func editor(draft: Draft) -> some View {
        // The Draft panel can be 320 pt wide, narrower than a check panel alone. Beside
        // the editor, a check panel made the row wider than the Draft panel: the editor
        // was laid out at that width, and its text wrapped past the panel's edges. So in
        // the Draft panel the check panels go under the editor, at the panel's width.
        Group {
            if isCompact {
                VStack(spacing: 0) {
                    editorColumn(draft: draft)
                        .frame(minHeight: 160)
                    checkPanels
                }
                .environment(\.checkPanelsStacked, true)
            } else {
                HStack(spacing: 0) {
                    editorColumn(draft: draft)
                    checkPanels
                }
            }
        }
        // The window says which draft this is and its state (BLUESKY.md, "A toolbar of
        // verbs"): title the draft's name, subtitle saved state, words and sources.
        // The draft panel is compact and leaves the window to its section.
        .modifier(DraftWindowTitle(model: model, isEnabled: !isCompact))
    }

    private func editorColumn(draft: Draft) -> some View {
        VStack(spacing: 0) {
            titleBar(draft: draft)
            Divider()
            RichTextToolbar(
                onBold: { commands.store.apply(.toggleBold) },
                onItalic: { commands.store.apply(.toggleItalic) },
                onCode: { commands.store.apply(.toggleInlineCode) },
                onHeading: { level in
                    let kind: ParagraphKind = level == 1 ? .heading1 : level == 2 ? .heading2 : .heading3
                    commands.store.apply(.setParagraph(kind))
                },
                onBullet: { commands.store.apply(.setParagraph(.bullet)) },
                onNumbered: { commands.store.apply(.setParagraph(.numbered)) },
                onQuote: { commands.store.apply(.setParagraph(.blockquote)) },
                onBody: { commands.store.apply(.setParagraph(.body)) },
                onLink: { showLinkSheet = true }
            )
            // Never wider than the pane, for the same reason as the title bar.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            Divider()
            RichTextEditorHosted(
                attributed: $model.editorAttributed,
                commands: commands,
                theme: app.theme,
                menuBuilder: factCheckMenuItems,
                onCitedQuote: { model.addSource(fromCitedQuote: $0) },
                curlsQuotes: app.smartQuotesAutoConvert
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fontPane(editorPane)
    }

    @ViewBuilder
    private var checkPanels: some View {
        if !isFactCheckIdle {
            Divider()
            FactCheckPanel(
                model: model,
                onLocate: locateClaim,
                onApplyCorrection: applyCorrection
            )
            .fontPane(.sidePanel)
        }
        if model.isReadyPanelOpen {
            Divider()
            ReadyPanel(
                model: model,
                position: readinessRange,
                onLocate: locateReadinessIssue,
                onApply: applyReadinessCorrection,
                onShowProof: showProofIssue,
                onFixProof: fixProofIssue
            )
            .fontPane(.sidePanel)
        }
        if !model.isStyleIdle {
            Divider()
            StylePanel(model: model, onLocate: locateStylePassage,
                       onShowProof: showProofIssue, onFixProof: fixProofIssue)
                .fontPane(.sidePanel)
        }
    }

    private var isFactCheckIdle: Bool {
        if case .idle = model.factCheckPhase { return true } else { return false }
    }

    private func factCheckMenuItems(for range: NSRange) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if range.length > 0,
           let storage = commands.store.textView?.textStorage {
            let captured = storage.attributedSubstring(from: range).string
            items.append(ClosureMenuItem(title: "Fact-check selection") { [weak model] in
                model?.startFactCheck(selection: captured, selectionLocation: range.location)
            })
        }
        items.append(ClosureMenuItem(title: "Fact-check entire draft") { [weak model] in
            model?.startFactCheck(selection: nil)
        })
        return items
    }

    private func locateClaim(_ claim: FactCheckClaimState) {
        guard let tv = commands.store.textView else { return }
        guard let found = CorrectionSplice.locate(claim.claim, in: tv.string, near: claim.offset) else {
            NSSound.beep()
            return
        }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(found)
        tv.scrollRangeToVisible(found)
    }

    /// Find a style passage in the editor. The checker quotes the plain copy it read, where a
    /// link is written [label](address) and a list item starts "• "; the editor shows neither, so
    /// those are taken out before looking. A long passage that isn't found whole is looked for
    /// by its first line.
    private func locateStylePassage(_ passage: String) {
        var plain = passage.replacingOccurrences(
            of: #"\[([^\]\n]+)\]\((https?://[^)\s]+)\)"#, with: "$1", options: .regularExpression)
        plain = plain.replacingOccurrences(
            of: #"(?m)^\u2022 "#, with: "", options: .regularExpression)
        plain = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tv = commands.store.textView else { return }
        let haystack = tv.string as NSString
        var found = haystack.range(of: plain)
        if found.location == NSNotFound, let first = plain.split(separator: "\n").first {
            found = haystack.range(of: String(first.prefix(80)))
        }
        guard found.location != NSNotFound else {
            NSSound.beep()
            return
        }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(found)
        tv.scrollRangeToVisible(found)
    }

    /// Where a Ready-panel claim is in the editor now. Its stored offset is in the Markdown the
    /// fact-check read, so it's only a hint for which occurrence to pick.
    private func readinessRange(_ issue: ReadinessIssue) -> NSRange? {
        guard let tv = commands.store.textView else { return nil }
        return CorrectionSplice.locate(issue.text, in: tv.string, near: issue.offset)
    }

    private func locateReadinessIssue(_ issue: ReadinessIssue) {
        guard let tv = commands.store.textView, let found = readinessRange(issue) else {
            NSSound.beep()
            return
        }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(found)
        tv.scrollRangeToVisible(found)
    }

    /// Apply a Ready-panel claim's correction the way the Fact-check panel does.
    private func applyReadinessCorrection(_ issue: ReadinessIssue) -> Bool {
        let claim = FactCheckClaimState(
            id: issue.claimId,
            claim: issue.text,
            kind: nil,
            offset: issue.offset,
            status: .verified,
            verdict: issue.verdict.flatMap(FactCheckVerdict.init(rawValue:)),
            suggestedCorrection: issue.suggestedCorrection
        )
        return applyCorrection(claim)
    }

    /// Put the claim's correction into the draft. Only the words that change are replaced, and
    /// the correction's edges are fitted to the copy around the claim (see CorrectionSplice).
    private func applyCorrection(_ claim: FactCheckClaimState) -> Bool {
        guard let correction = claim.suggestedCorrection,
              let tv = commands.store.textView,
              let storage = tv.textStorage else { return false }
        let text = tv.string
        guard let found = CorrectionSplice.locate(claim.claim, in: text, near: claim.offset) else {
            NSSound.beep()
            return false
        }
        guard let edit = CorrectionSplice.edit(replacing: found, with: correction, in: text) else {
            // The draft already says this.
            model.markClaimApplied(claim.id)
            return true
        }
        // The new words take the formatting of the text they replace, or of the text just before
        // an insertion.
        let attrAt = edit.range.length > 0
            ? edit.range.location
            : max(0, min(edit.range.location - 1, storage.length - 1))
        let baseAttrs = storage.length > 0 ? storage.attributes(at: attrAt, effectiveRange: nil) : [:]
        guard tv.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return false }
        storage.replaceCharacters(in: edit.range,
                                  with: NSAttributedString(string: edit.replacement, attributes: baseAttrs))
        tv.didChangeText()
        let newRange = NSRange(location: edit.range.location, length: (edit.replacement as NSString).length)
        tv.setSelectedRange(newRange)
        tv.scrollRangeToVisible(newRange)
        model.editorAttributed = NSAttributedString(attributedString: storage)
        model.saveChange(origin: .factcheck)
        model.markClaimApplied(claim.id)
        if model.proofChecked { model.proofread() }
        return true
    }

    /// Where a spelling or grammar finding is now. The draft may have changed since the check,
    /// so a position that no longer holds what was found is checked again.
    private func liveRange(of issue: ProofIssue) -> NSRange? {
        guard let tv = commands.store.textView else { return nil }
        let ns = tv.string as NSString
        if NSMaxRange(issue.range) <= ns.length, ns.substring(with: issue.range) == issue.found {
            return issue.range
        }
        model.proofread()
        if let again = model.proofIssues.first(where: { $0.kind == issue.kind && $0.found == issue.found }) {
            return again.range
        }
        return nil
    }

    private func showProofIssue(_ issue: ProofIssue) {
        guard let tv = commands.store.textView, let range = liveRange(of: issue) else {
            NSSound.beep()
            return
        }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(range)
        tv.scrollRangeToVisible(range)
    }

    private func fixProofIssue(_ issue: ProofIssue) {
        guard let fix = issue.suggestion,
              let tv = commands.store.textView,
              let storage = tv.textStorage,
              let range = liveRange(of: issue),
              tv.shouldChangeText(in: range, replacementString: fix) else {
            NSSound.beep()
            return
        }
        let attrs = storage.attributes(at: range.location, effectiveRange: nil)
        storage.replaceCharacters(in: range, with: NSAttributedString(string: fix, attributes: attrs))
        tv.didChangeText()
        let newRange = NSRange(location: range.location, length: (fix as NSString).length)
        tv.setSelectedRange(newRange)
        tv.scrollRangeToVisible(newRange)
        model.editorAttributed = NSAttributedString(attributedString: storage)
        model.proofread()
    }

    private var hasSelection: Bool {
        (commands.store.textView?.selectedRange().length ?? 0) > 0
    }

    private func runFactCheck(useSelection: Bool) {
        var selectionText: String? = nil
        if useSelection,
           let tv = commands.store.textView,
           let storage = tv.textStorage,
           tv.selectedRange().length > 0 {
            selectionText = storage.attributedSubstring(from: tv.selectedRange()).string
        }
        model.startFactCheck(selection: selectionText,
                             selectionLocation: commands.store.textView?.selectedRange().location ?? 0)
    }

    @ViewBuilder
    private func titleBar(draft: Draft) -> some View {
        if isCompact {
            compactTitleBar(draft: draft)
        } else {
            fullTitleBar(draft: draft)
        }
    }

    private func fullTitleBar(draft: Draft) -> some View {
        HStack(spacing: Spacing.medium) {
            TextField("Untitled", text: $model.titleDraft, onEditingChanged: { _ in model.titleChanged() })
                .textFieldStyle(.plain)
                .paneFont(.title2).bold()
                .accessibilityLabel("Draft title")
            Picker("Status", selection: Binding(
                get: { model.statusDraft },
                set: { model.statusDraft = $0; model.statusChanged() }
            )) {
                ForEach(DraftStatus.allCases, id: \.self) { s in
                    Text(s.label).tag(s)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .labelsHidden()
            .accessibilityLabel("Draft status")
            publicationMenu(draft: draft)
            Spacer()
            if model.isDirty {
                Circle()
                    .fill(StatusTone.caution.accent)
                    .frame(width: 6, height: 6)
                    .help("Unsaved changes")
                    .accessibilityLabel("Unsaved changes")
            }
            sourcesButton
        }
        .padding(Spacing.large)
        .composerSurface(.chrome)
    }

    /// Which publication the draft is for, which chooses its style checks.
    private func publicationMenu(draft: Draft) -> some View {
        Menu {
            ForEach(Publication.allCases, id: \.self) { p in
                Button {
                    model.setPublication(p)
                } label: {
                    if draft.publication == p {
                        Label(p.label, systemImage: "checkmark")
                    } else {
                        Text(p.label)
                    }
                }
            }
        } label: {
            Text(draft.publication?.label ?? "Publication…")
                .foregroundStyle(draft.publication == nil ? .secondary : .primary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("The publication this draft is for, which chooses its style checks")
        .accessibilityLabel("Publication")
    }

    /// The Draft panel can be 320 pt wide, and its title, status, publication, sources and
    /// actions don't fit one row at that width. A row wider than the panel widens the whole
    /// editor with it: the text then wraps at the row's width and runs past the panel's
    /// edges. So the controls take a second row when one row doesn't fit, and the bar
    /// never asks for more width than the panel has.
    private func compactTitleBar(draft: Draft) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.small) {
                compactTitleField
                compactDirtyDot
                compactStatusPicker
                publicationMenu(draft: draft)
                sourcesButton
                compactActionsMenu(draft: draft)
            }
            VStack(alignment: .leading, spacing: Spacing.small) {
                HStack(spacing: Spacing.small) {
                    compactTitleField
                    compactDirtyDot
                    compactActionsMenu(draft: draft)
                }
                HStack(spacing: Spacing.small) {
                    compactStatusPicker
                    publicationMenu(draft: draft)
                    Spacer(minLength: 0)
                    sourcesButton
                }
            }
        }
        .padding(.horizontal, Spacing.medium)
        .padding(.vertical, Spacing.small)
        // At a large text size even two rows can be wider than the panel. The bar is
        // cut off at its trailing edge then, which leaves the editor at the panel's width.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .composerSurface(.chrome)
    }

    private var compactTitleField: some View {
        TextField("Untitled", text: $model.titleDraft, onEditingChanged: { _ in model.titleChanged() })
            .textFieldStyle(.plain)
            .paneFont(.headline)
            .frame(minWidth: 60, idealWidth: 140, maxWidth: .infinity)
            .accessibilityLabel("Draft title")
    }

    private var compactDirtyDot: some View {
        Circle()
            .fill(model.isDirty ? StatusTone.caution.accent : Color.clear)
            .frame(width: 6, height: 6)
            .help(model.isDirty ? "Unsaved changes" : "Saved")
            .accessibilityLabel(model.isDirty ? "Unsaved changes" : "Saved")
    }

    private var compactStatusPicker: some View {
        Picker("Status", selection: Binding(
            get: { model.statusDraft },
            set: { model.statusDraft = $0; model.statusChanged() }
        )) {
            ForEach(DraftStatus.allCases, id: \.self) { s in
                Text(s.label).tag(s)
            }
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .labelsHidden()
        .accessibilityLabel("Draft status")
    }

    private func compactActionsMenu(draft: Draft) -> some View {
        Menu {
            Section("Assist") {
                ForEach(DraftAssistAction.allCases, id: \.self) { action in
                    Button(action.label) { runAssist(action) }
                }
            }
            Section("Fact-check") {
                Button("Fact-check selection") { runFactCheck(useSelection: true) }
                    .disabled(!hasSelection)
                Button("Fact-check entire draft") { runFactCheck(useSelection: false) }
            }
            Section("Style") {
                Button("Check style") { model.startStyleCheck() }
            }
            Section("Format") {
                Button("Convert straight quotes to smart quotes") { applySmartQuotes(scope: .all) }
            }
            Section("Export") {
                Button("Markdown (.md)…") { exportMarkdown(draft: draft) }
                Button("HTML (.html)…") { exportHTML(draft: draft) }
                Button("Copy HTML to Clipboard") { copyHTML(draft: draft) }
                googleDocsButtons(draft: draft)
            }
            Section {
                Button("Save", action: { model.save() })
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.isDirty)
                Button("Delete…", role: .destructive) { model.requestDelete(draft) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Draft actions")
        .accessibilityLabel("Draft actions")
    }

    @ViewBuilder
    private var sourcesButton: some View {
        if !model.sources.isEmpty {
            Button {
                showSourcesPopover.toggle()
            } label: {
                Label("\(model.sources.count)", systemImage: "link")
            }
            .buttonStyle(.borderless)
            .help("Sources composing this draft")
            .accessibilityLabel("\(model.sources.count) source\(model.sources.count == 1 ? "" : "s")")
            .popover(isPresented: $showSourcesPopover, arrowEdge: .bottom) {
                sourcesPopoverContent
            }
        }
    }

    private var sourcesPopoverContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Sources")
                    .paneFont(.headline)
                Spacer()
                Text("\(model.sources.count)")
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Spacing.large)
            .padding(.top, Spacing.medium)
            .padding(.bottom, Spacing.small)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(uniqueSources()) { row in
                        sourceRow(row)
                        Divider().opacity(0.4)
                    }
                }
            }
        }
        .frame(width: 360, height: min(400, CGFloat(60 + uniqueSources().count * 70)))
    }

    private struct GroupedSource: Identifiable {
        let id: String   // item_id
        let title: String?
        let author: String?
        let url: String?
        let sources: [DraftSource]
    }

    private func uniqueSources() -> [GroupedSource] {
        let dict = Dictionary(grouping: model.sources, by: { $0.itemId })
        return dict
            .map { (itemId, group) in
                let first = group.first
                return GroupedSource(
                    id: itemId,
                    title: first?.itemTitle,
                    author: first?.itemAuthor,
                    url: first?.itemUrl,
                    sources: group
                )
            }
            .sorted { ($0.sources.first?.addedAt ?? "") < ($1.sources.first?.addedAt ?? "") }
    }

    /// "stratechery.com · Ben Thompson": the outlet, then the author when there is one.
    private func sourceByline(_ group: GroupedSource) -> String? {
        let parts = [QuotePrefill.outletName(forURL: group.url ?? ""), group.author]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func sourceRow(_ group: GroupedSource) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            HStack(alignment: .center, spacing: Spacing.small) {
                FaviconView(pageURL: group.url)
                Button {
                    app.openItem(id: group.id)
                    showSourcesPopover = false
                } label: {
                    Text(group.title ?? "(untitled)")
                        .paneFont(.subheadline).bold()
                        .lineLimit(1)
                }
                .buttonStyle(.link)
                Spacer(minLength: 8)
                Text("\(group.sources.count)")
                    .paneFont(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let byline = sourceByline(group) {
                Text(byline)
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack {
                if let link = group.url.flatMap(URL.init(string:)) {
                    Link("Open Article", destination: link)
                        .paneFont(.caption2)
                }
                Spacer()
                Button("Remove all", role: .destructive) {
                    for s in group.sources { model.removeSource(s) }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .paneFont(.caption2)
            }
        }
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
    }

    @ViewBuilder
    private func googleDocsButtons(draft: Draft) -> some View {
        switch model.googleDocsPhase {
        case .sending:
            Button("Sending to Google Docs…") {}.disabled(true)
        case .signingIn:
            Button("Waiting for Google Sign-in…") {}.disabled(true)
            Button("Cancel Sending") { model.cancelGoogleDocs() }
        default:
            Button("Send to Google Docs") { model.sendToGoogleDocs() }
        }
        if let url = draft.googleDocUrl {
            Button("Open in Google Docs") { model.openGoogleDoc(url) }
        }
    }

    private func filename(for draft: Draft, ext: String) -> String {
        let base = (draft.title?.isEmpty == false ? draft.title! : "Untitled")
        let safe = base.replacingOccurrences(
            of: "[^A-Za-z0-9 _-]", with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespaces)
        return (safe.isEmpty ? "Untitled" : safe) + "." + ext
    }

    private func exportMarkdown(draft: Draft) {
        let markdown = MarkdownConverter.markdown(from: model.editorAttributed)
        let body: String
        if let t = draft.title, !t.isEmpty, !markdown.hasPrefix("# ") {
            body = "# \(t)\n\n\(markdown)"
        } else {
            body = markdown
        }
        savePanel(
            suggested: filename(for: draft, ext: "md"),
            type: UTType(filenameExtension: "md") ?? .plainText,
            contents: body
        )
    }

    private func exportHTML(draft: Draft) {
        let markdown = MarkdownConverter.markdown(from: model.editorAttributed)
        let html = MarkdownExporter.html(from: markdown, title: draft.title)
        savePanel(
            suggested: filename(for: draft, ext: "html"),
            type: .html,
            contents: html
        )
    }

    private func copyHTML(draft: Draft) {
        let markdown = MarkdownConverter.markdown(from: model.editorAttributed)
        let html = MarkdownExporter.htmlBody(from: markdown)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(html, forType: .html)
        pb.setString(html, forType: .string)
    }

    private func savePanel(suggested: String, type: UTType, contents: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggested
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? contents.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func applySmartQuotes(scope: SmartQuotesScope) {
        guard let tv = commands.store.textView, let storage = tv.textStorage else { return }
        let selection = tv.selectedRange()
        let target: NSRange = (scope == .selection && selection.length > 0)
            ? selection
            : NSRange(location: 0, length: storage.length)
        let changes = SmartQuotes.convertInPlace(storage, range: target)
        guard changes > 0 else { return }
        tv.didChangeText()
        tv.setSelectedRange(target)
        model.editorAttributed = NSAttributedString(attributedString: storage)
    }

    private func runAssist(_ action: DraftAssistAction) {
        let tv = commands.store.textView
        let storage = tv?.textStorage
        let range = tv?.selectedRange() ?? NSRange(location: 0, length: 0)
        let selectionText: String? = {
            guard let storage, range.length > 0 else { return nil }
            return storage.attributedSubstring(from: range).string
        }()
        let fullRange = NSRange(location: 0, length: storage?.length ?? 0)
        let targetRange = range.length > 0 ? range : fullRange
        model.runAssist(action: action, selection: targetRange, selectionText: selectionText)
    }

    @ViewBuilder
    private var assistSheet: some View {
        switch model.assistState {
        case .idle:
            EmptyView()
        case .running(let action):
            VStack(spacing: Spacing.large) {
                ProgressView()
                Text("\(action.label) in progress…").paneFont(.headline)
                Text(action.description).paneFont(.caption).foregroundStyle(.secondary)
                Button("Cancel") { model.dismissAssist() }
            }
            .padding(Spacing.xxxlarge)
            .frame(minWidth: 360)
        case .error(let msg):
            VStack(alignment: .leading, spacing: Spacing.medium) {
                Label("Assist failed", systemImage: "exclamationmark.triangle")
                    .paneFont(.headline)
                Text(msg).paneFont(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Dismiss") { model.dismissAssist() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(Spacing.xlarge)
            .frame(minWidth: 420)
        case .ready(let action, let selection, let suggestion, let check):
            VStack(alignment: .leading, spacing: Spacing.medium) {
                HStack {
                    Label(action.label, systemImage: FeatureSymbol.assist).paneFont(.headline)
                    Spacer()
                }
                Text(action.description).paneFont(.caption).foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    Text(suggestion)
                        .paneFont(.body, design: .default)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 520, minHeight: 220, idealHeight: 360)
                if let check, !check.clean {
                    AssistChangedFactsView(changes: check.changes)
                }
                HStack {
                    Button("Copy") {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(suggestion, forType: .string)
                    }
                    Spacer()
                    Button("Cancel") { model.dismissAssist() }
                    Button("Replace") { accept(suggestion: suggestion, range: selection) }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(Spacing.xlarge)
        }
    }

    private func accept(suggestion: String, range: NSRange) {
        guard let tv = commands.store.textView,
              let storage = tv.textStorage else {
            model.dismissAssist()
            return
        }
        let replacement = MarkdownConverter.attributedString(from: suggestion)
        let safe = NSRange(
            location: min(range.location, storage.length),
            length: min(range.length, max(0, storage.length - range.location))
        )
        storage.replaceCharacters(in: safe, with: replacement)
        let newLen = (replacement.string as NSString).length
        tv.setSelectedRange(NSRange(location: safe.location, length: newLen))
        model.editorAttributed = NSAttributedString(attributedString: storage)
        model.saveChange(origin: .assist)
        model.dismissAssist()
    }

    private var linkSheet: some View {
        VStack(alignment: .leading, spacing: Spacing.medium) {
            Text("Insert link").paneFont(.headline)
            TextField("https://…", text: $linkURLDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 360)
            HStack {
                Spacer()
                Button("Cancel") { showLinkSheet = false }
                Button("Apply") {
                    if let url = URL(string: linkURLDraft), !linkURLDraft.isEmpty {
                        commands.store.apply(.insertLink(url))
                    }
                    showLinkSheet = false
                    linkURLDraft = ""
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.xlarge)
    }
}

/// The facts an Assist suggestion changed, shown under the suggestion before the writer
/// replaces anything. Shown only when there is something to report.
private struct AssistChangedFactsView: View {
    let changes: [AssistChangedFact]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            Label(
                changes.count == 1 ? "1 fact changed" : "\(changes.count) facts changed",
                systemImage: "exclamationmark.triangle"
            )
            .paneFont(.subheadline)
            .foregroundStyle(.orange)
            ForEach(changes, id: \.self) { change in
                Text(change.summary)
                    .paneFont(.caption)
                    .textSelection(.enabled)
                    .help(change.detail)
            }
            Text("Check these against your sources before replacing.")
                .paneFont(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.medium)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }
}

/// The draft's name as the window title and its state as the subtitle.
private struct DraftWindowTitle: ViewModifier {
    @ObservedObject var model: DraftsModel
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled, case .editing = model.editorState {
            content
                .navigationTitle(model.titleDraft.isEmpty ? "Untitled Draft" : model.titleDraft)
                .navigationSubtitle(DraftsModel.statusLine(
                    isDirty: model.isDirty,
                    words: DraftsModel.wordCount(model.editorAttributed.string),
                    sources: model.sources.count))
        } else {
            content
        }
    }
}

// MARK: - Check panel width

private struct CheckPanelsStackedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True in the Draft panel, where the check panels sit under the editor instead of
    /// beside it and take the panel's width.
    var checkPanelsStacked: Bool {
        get { self[CheckPanelsStackedKey.self] }
        set { self[CheckPanelsStackedKey.self] = newValue }
    }
}

private struct CheckPanelWidth: ViewModifier {
    let width: CGFloat
    @Environment(\.checkPanelsStacked) private var stacked

    func body(content: Content) -> some View {
        if stacked {
            content.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content.frame(width: width)
        }
    }
}

extension View {
    /// A check panel's fixed width beside the editor, or the full width under it.
    func checkPanelWidth(_ width: CGFloat) -> some View {
        modifier(CheckPanelWidth(width: width))
    }
}
