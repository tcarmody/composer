import AppKit
import SwiftUI
import DPUI

/// The style check beside the draft: The Batch style checker's fixes and flags, decided one by
/// one, then applied to the draft in one step. See DraftsModel+Style.swift for what each action
/// does, and backend/services/style.py for the checker itself.
struct StylePanel: View {
    @ObservedObject var model: DraftsModel
    @Environment(\.colorScheme) private var scheme
    var onLocate: (String) -> Void
    var onShowProof: (ProofIssue) -> Void = { _ in }
    var onFixProof: (ProofIssue) -> Void = { _ in }

    @State private var showFixes = true
    @State private var chosenPlan: String = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                // Plain VStack, as in FactCheckPanel: a LazyVStack here can loop on relayout.
                VStack(alignment: .leading, spacing: Spacing.small) {
                    banners
                    proofBlock
                    if let check = model.styleCheck {
                        summary(check)
                        if check.genre.genre == "research summary" {
                            rewriteBlock(check)
                        }
                        fixesBlock(check)
                        flagsBlock(check)
                        notAppliedBlock
                    } else if case .starting = model.stylePhase {
                        HStack(spacing: Spacing.small) {
                            ProgressView().controlSize(.small)
                            Text("Saving and reading the draft…")
                                .paneFont(.caption).foregroundStyle(.secondary)
                        }
                        .padding(Spacing.medium)
                    }
                }
                .padding(Spacing.medium)
            }
            if model.styleCheck != nil {
                Divider()
                footer
            }
        }
        .checkPanelWidth(380)
        .composerSurface(.chrome)
        .onAppear { if model.stylePlans == nil { model.loadStylePlans() } }
    }

    // MARK: - Header and footer

    private var header: some View {
        HStack(spacing: Spacing.medium) {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Text("Style").paneFont(.headline)
                Text(statusText)
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Menu {
                if let plans = model.stylePlans?.plans {
                    ForEach(plans) { plan in
                        Button {
                            chosenPlan = plan.id
                            model.startStyleCheck(plan: plan.id, fresh: true)
                        } label: {
                            Text(plan.available ? plan.label : "\(plan.label) — not set up")
                        }
                        .disabled(!plan.available)
                        .help(plan.available ? plan.label : plan.whyNot)
                    }
                    Divider()
                }
                Button("Check again") {
                    model.startStyleCheck(plan: chosenPlan.isEmpty ? nil : chosenPlan, fresh: true)
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Check again, or choose the models")
            Button {
                model.cancelStyleCheck()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Close")
        }
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.medium)
    }

    private var statusText: String {
        switch model.stylePhase {
        case .idle: return ""
        case .starting: return "Reading the draft…"
        case .error: return "Failed"
        case .ready:
            guard let check = model.styleCheck else { return "" }
            if check.applied { return "Applied to the draft" }
            if check.reading.isRunning {
                let done = check.reading.done.count
                let all = done + check.reading.pending.count
                return all == 0 ? "Reading the draft…" : "\(done) of \(all) checks back"
            }
            if check.rewriting.isRunning { return "Rewriting the sections…" }
            return "\(check.openFlags) open of \(check.flags.count) · \(check.activeFixes) fixes"
        }
    }

    private var footer: some View {
        let check = model.styleCheck
        let count = (check?.activeFixes ?? 0) + (check?.takenFlags ?? 0)
        let blocked = model.isStyleStale || (check?.applied ?? true)
            || (check?.isWorking ?? true) || model.styleBusy
        return HStack(spacing: Spacing.small) {
            if model.styleBusy { ProgressView().controlSize(.small) }
            Text(count == 0 ? "Nothing to apply" : "\(count) change\(count == 1 ? "" : "s") to apply")
                .paneFont(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Apply to Draft") { model.applyStyleCheck() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(blocked || count == 0)
                .help("Write the fixes and the accepted flags into the draft")
        }
        .padding(.horizontal, Spacing.large)
        .padding(.vertical, Spacing.small)
    }

    // MARK: - Banners

    @ViewBuilder
    private var banners: some View {
        if case .error(let message) = model.stylePhase {
            banner(message, tone: .negative)
        }
        if let notice = model.styleNotice {
            banner(notice, tone: notice.hasPrefix("Applied") ? .positive : .caution)
        }
        if model.isStyleStale {
            banner("The draft has changed since it was checked, so these changes can't be "
                   + "applied. Check again.", tone: .caution)
        }
        if let guide = model.stylePlans?.guide, guide.bundled {
            banner("Using the bundled example guide, not The Batch's own.", tone: .neutral)
        }
        if let check = model.styleCheck {
            ForEach(check.notes, id: \.self) { banner($0, tone: .caution) }
            ForEach(check.passErrors.sorted(by: { $0.key < $1.key }), id: \.key) { label, error in
                banner("\(label) did not run: \(error)", tone: .negative)
            }
            if let defects = check.verification?.defects, !defects.isEmpty {
                banner("Stop: the safety check found a number, name, quotation or link that "
                       + "changed. Don't apply. "
                       + defects.map { "\($0.kind): \($0.detail)" }.joined(separator: " "),
                       tone: .negative)
            }
        }
    }

    private func banner(_ text: String, tone: StatusTone) -> some View {
        Text(text)
            .paneFont(.caption)
            .foregroundStyle(tone == .neutral ? Color.secondary : tone.accent)
            .padding(Spacing.medium)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tone.fill(scheme))
            .cornerRadius(6)
            .textSelection(.enabled)
    }

    private func summary(_ check: StyleCheck) -> some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            Text("Read as a \(check.genre.label)"
                 + (check.plan.map { " with \($0.label)" } ?? "") + ".")
                .paneFont(.caption)
                .foregroundStyle(.secondary)
            if check.reading.isRunning {
                HStack(spacing: Spacing.small) {
                    ProgressView().controlSize(.small)
                    Text(waiting(check.reading))
                        .paneFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func waiting(_ reading: StyleReading) -> String {
        if reading.phase == "finishing" {
            return "All the checks are back; writing repairs for the flags that need one."
        }
        let pending = reading.pending.map { $0.replacingOccurrences(
            of: #"^Pass \w+ — "#, with: "", options: .regularExpression) }
        return pending.isEmpty ? "Starting the reading passes."
            : "Still waiting on \(pending.joined(separator: ", ")). Their flags arrive together."
    }

    // MARK: - Research summaries

    @ViewBuilder
    private func rewriteBlock(_ check: StyleCheck) -> some View {
        let rw = check.rewriting
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            if rw.isRunning {
                HStack(spacing: Spacing.small) {
                    ProgressView().controlSize(.small)
                    Text("Rewriting the sections to accord with each other…")
                        .paneFont(.caption).foregroundStyle(.secondary)
                }
            } else {
                if rw.state == "done" {
                    Text(rw.sections == 0 ? "No section needed rewriting."
                         : "\(rw.sections) section\(rw.sections == 1 ? "" : "s") rewritten; each is a flag below.")
                        .paneFont(.caption)
                    ForEach(rw.accordAfter, id: \.self) { d in
                        Text("Still out of accord: \(d.section) — \(d.problem)")
                            .paneFont(.caption2).foregroundStyle(.secondary)
                    }
                }
                Button(rw.state == "idle" ? "Rewrite the Sections" : "Rewrite Them Again") {
                    model.rewriteStyleSections()
                }
                .controlSize(.small)
                .disabled(check.reading.isRunning || model.styleBusy || check.applied)
                .help("Rewrite each section, read the article whole, and rewrite again the "
                      + "sections out of accord with the rest")
            }
        }
        .padding(Spacing.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.02))
        .cornerRadius(6)
    }

    // MARK: - Spelling and grammar

    @State private var showProof = true

    @ViewBuilder
    private var proofBlock: some View {
        if model.proofChecked {
            DisclosureGroup(isExpanded: $showProof) {
                VStack(alignment: .leading, spacing: Spacing.xsmall) {
                    if model.proofIssues.isEmpty {
                        Text("Nothing found.").paneFont(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(model.proofIssues) { issue in
                        ProofRow(issue: issue,
                                 onShow: { onShowProof(issue) },
                                 onFix: { onFixProof(issue) },
                                 onIgnore: { model.ignoreProofIssue(issue) })
                    }
                }
                .padding(.top, Spacing.xsmall)
            } label: {
                HStack {
                    Text("Spelling and grammar (\(model.proofIssues.count))")
                        .paneFont(.subheadline, weight: .bold)
                    Spacer()
                    Button { model.proofread() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).controlSize(.small)
                        .help("Check spelling and grammar again")
                }
            }
        }
    }

    // MARK: - Fixes

    private func fixesBlock(_ check: StyleCheck) -> some View {
        DisclosureGroup(isExpanded: $showFixes) {
            VStack(alignment: .leading, spacing: Spacing.xsmall) {
                if check.fixes.isEmpty {
                    Text("None.").paneFont(.caption).foregroundStyle(.secondary)
                }
                ForEach(check.fixes) { fix in
                    FixRow(fix: fix,
                           disabled: model.styleBusy || check.applied,
                           onToggle: { model.toggleStyleFix(fix) },
                           onLocate: { onLocate(fix.before) })
                }
            }
            .padding(.top, Spacing.xsmall)
        } label: {
            Text("Fixes made without asking (\(check.fixes.count))")
                .paneFont(.subheadline, weight: .bold)
        }
    }

    // MARK: - Flags

    private func flagsBlock(_ check: StyleCheck) -> some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            Text("Flags (\(check.flags.count))").paneFont(.subheadline, weight: .bold)
            if check.flags.isEmpty {
                Text(check.reading.isRunning ? "None yet." : "Nothing to decide.")
                    .paneFont(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(check.flags.enumerated()), id: \.element.id) { index, flag in
                FlagRow(
                    number: index + 1,
                    flag: flag,
                    disabled: model.styleBusy || check.applied,
                    canRegenerate: !check.reading.isRunning,
                    onDecide: { action, text in model.decideStyleFlag(flag, action, text: text) },
                    onLocate: { onLocate(flag.passage) }
                )
            }
        }
    }

    @ViewBuilder
    private var notAppliedBlock: some View {
        if !model.styleNotApplied.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.xsmall) {
                Text("Make these by hand").paneFont(.subheadline, weight: .bold)
                Text("They would have cut a bold, italic or code run in two, so they weren't written.")
                    .paneFont(.caption).foregroundStyle(.secondary)
                ForEach(model.styleNotApplied, id: \.self) { item in
                    VStack(alignment: .leading, spacing: Spacing.tight) {
                        Text(item.was).strikethrough().paneFont(.caption)
                        Text(item.now.isEmpty ? "(cut)" : item.now).paneFont(.caption)
                            .foregroundStyle(StatusTone.positive.accent)
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: - Rows

struct ProofRow: View {
    let issue: ProofIssue
    let onShow: () -> Void
    let onFix: () -> Void
    let onIgnore: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.small) {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                HStack(spacing: Spacing.xsmall) {
                    Text(Self.visible(issue.found)).strikethrough()
                        .foregroundStyle(StatusTone.negative.accent)
                    if let fix = issue.suggestion {
                        Image(systemName: "arrow.right").paneFont(.caption2)
                        Text(Self.visible(fix)).foregroundStyle(StatusTone.positive.accent)
                    }
                }
                .paneFont(.caption)
                Text("\(issue.kind.label). \(issue.message)")
                    .paneFont(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(action: onShow) { Image(systemName: "scope") }
                .buttonStyle(.borderless).controlSize(.small)
                .help("Find in the draft")
            if issue.suggestion != nil {
                Button("Fix", action: onFix).controlSize(.small)
            }
            Button("Ignore", action: onIgnore).controlSize(.small)
        }
        .padding(.vertical, Spacing.tight)
    }

    /// Spaces made visible, so "two spaces" reads as something.
    private static func visible(_ s: String) -> String {
        s.replacingOccurrences(of: " ", with: "\u{2423}")
    }
}

private struct FixRow: View {
    let fix: StyleFix
    let disabled: Bool
    let onToggle: () -> Void
    let onLocate: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.small) {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                HStack(spacing: Spacing.xsmall) {
                    Text(fix.before).strikethrough()
                        .foregroundStyle(StatusTone.negative.accent)
                    Image(systemName: "arrow.right").paneFont(.caption2)
                    Text(fix.after).foregroundStyle(StatusTone.positive.accent)
                }
                .paneFont(.caption)
                .opacity(fix.reverted ? 0.45 : 1)
                Text(fix.why).paneFont(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(action: onLocate) { Image(systemName: "scope") }
                .buttonStyle(.borderless).controlSize(.small)
                .help("Find in the draft")
            Button(fix.reverted ? "Restore" : "Undo", action: onToggle)
                .controlSize(.small)
                .disabled(disabled)
        }
        .padding(.vertical, Spacing.tight)
    }
}

private struct FlagRow: View {
    @Environment(\.colorScheme) private var scheme
    let number: Int
    let flag: StyleFlag
    let disabled: Bool
    let canRegenerate: Bool
    let onDecide: (StyleFlagAction, String?) -> Void
    let onLocate: () -> Void

    @State private var editing = false
    @State private var editText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack(alignment: .top, spacing: Spacing.small) {
                Text("\(number)")
                    .paneFont(.caption, weight: .bold)
                    .monospacedDigit()
                    .frame(minWidth: 16)
                VStack(alignment: .leading, spacing: Spacing.tight) {
                    if let location = flag.location, !location.isEmpty {
                        Text(location).paneFont(.caption2, weight: .bold).foregroundStyle(.secondary)
                    }
                    Text(flag.why)
                        .paneFont(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer()
                if flag.anchored {
                    Button(action: onLocate) { Image(systemName: "scope") }
                        .buttonStyle(.borderless).controlSize(.small)
                        .help("Find in the draft")
                }
            }
            change
            if let note = flag.note, !note.isEmpty {
                Text(note).paneFont(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if editing {
                TextEditor(text: $editText)
                    .paneFont(.callout)
                    .frame(minHeight: 60, maxHeight: 160)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                HStack {
                    Button("Use My Wording") {
                        onDecide(.edit, editText)
                        editing = false
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Cancel") { editing = false }
                }
                .controlSize(.small)
            } else {
                actions
            }
        }
        .padding(Spacing.medium)
        .background(Color.primary.opacity(0.02))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(tone.border(scheme), lineWidth: 1))
        .opacity(flag.isOpen ? 1 : 0.7)
    }

    private var tone: StatusTone {
        if flag.isTaken { return .positive }
        if flag.status == "dismissed" { return .neutral }
        return flag.hasSuggestion ? .caution : .neutral
    }

    @ViewBuilder
    private var change: some View {
        if flag.isSectionRewrite {
            Text(flag.wording)
                .paneFont(.caption)
                .lineLimit(8)
                .foregroundStyle(StatusTone.positive.accent)
                .textSelection(.enabled)
        } else if flag.deletion && flag.status != "edited" {
            Text(flag.passage).strikethrough().paneFont(.caption)
                .foregroundStyle(StatusTone.negative.accent)
            Text("Cut this.").paneFont(.caption2).foregroundStyle(.secondary)
        } else if flag.hasSuggestion || flag.status == "edited" {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Text(flag.passage).strikethrough().paneFont(.caption)
                    .foregroundStyle(StatusTone.negative.accent)
                Text(flag.wording).paneFont(.caption)
                    .foregroundStyle(StatusTone.positive.accent)
            }
            .textSelection(.enabled)
        } else {
            Text("\u{201C}\(flag.passage)\u{201D}").paneFont(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: Spacing.small) {
            if flag.isOpen {
                if flag.hasSuggestion && flag.anchored && !flag.queryOnly {
                    Button("Accept") { onDecide(.approve, nil) }
                        .buttonStyle(.borderedProminent)
                }
                if flag.anchored && !flag.queryOnly {
                    Button("Edit") {
                        editText = flag.hasSuggestion && !flag.deletion ? flag.proposal : flag.passage
                        editing = true
                    }
                }
                Button("Reject") { onDecide(.dismiss, nil) }
                if !flag.queryOnly && canRegenerate && !flag.isSectionRewrite {
                    Button("New Suggestion") { onDecide(.regenerate, nil) }
                        .help("Ask for a different repair")
                }
            } else {
                Text(flag.isTaken ? (flag.status == "edited" ? "Your wording" : "Accepted")
                     : (flag.settledBy ?? 0) > 0 ? "Made by flag \(flag.settledBy!)" : "Rejected")
                    .paneFont(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Undo") { onDecide(.reopen, nil) }
            }
        }
        .controlSize(.small)
        .disabled(disabled)
    }
}
