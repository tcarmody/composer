import SwiftUI
import DPUI

/// One list of what's still open before publishing: the last whole-draft fact-check's open
/// claims and the proofreader's findings, in the order they appear in the draft, then what
/// wasn't checked. See DraftsModel+Readiness.swift.
struct ReadyPanel: View {
    @ObservedObject var model: DraftsModel
    @Environment(\.colorScheme) private var scheme
    /// Where a claim is in the editor now, if it can be found
    var position: (ReadinessIssue) -> NSRange?
    var onLocate: (ReadinessIssue) -> Void
    var onApply: (ReadinessIssue) -> Bool
    var onShowProof: (ProofIssue) -> Void
    var onFixProof: (ProofIssue) -> Void

    private enum Row: Identifiable {
        case claim(ReadinessIssue)
        case proof(ProofIssue)

        var id: String {
            switch self {
            case .claim(let i): return i.id
            case .proof(let p): return "proof:" + p.id
            }
        }
    }

    /// Open claims and proofreader findings by where they are; claims that can't be found last
    private var rows: [Row] {
        let claims = (model.readiness?.issues ?? []).filter { !$0.dismissed }
        let placed: [(Int, Int, Row)] =
            claims.enumerated().map { i, c in (position(c)?.location ?? Int.max, i, .claim(c)) }
            + model.proofIssues.enumerated().map { i, p in (p.range.location, claims.count + i, .proof(p)) }
        return placed.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.small) {
                    if case .error(let message) = model.readinessPhase {
                        Text(message)
                            .paneFont(.caption)
                            .foregroundStyle(StatusTone.negative.accent)
                            .padding(Spacing.medium)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(StatusTone.negative.fill(scheme))
                            .cornerRadius(6)
                    }
                    if isReady {
                        Label("Ready. Nothing found is still open.", systemImage: "checkmark.seal.fill")
                            .paneFont(.callout)
                            .foregroundStyle(StatusTone.positive.accent)
                            .padding(Spacing.medium)
                    }
                    ForEach(rows) { row in
                        switch row {
                        case .claim(let issue):
                            ClaimIssueRow(
                                issue: issue,
                                onLocate: { onLocate(issue) },
                                onApply: { onApply(issue) },
                                onDismiss: { model.setReadinessIssue(issue, dismissed: true) }
                            )
                        case .proof(let issue):
                            ProofRow(issue: issue,
                                     onShow: { onShowProof(issue) },
                                     onFix: { onFixProof(issue) },
                                     onIgnore: { model.ignoreProofIssue(issue) })
                                .padding(.horizontal, Spacing.medium)
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .stroke(StatusTone.neutral.border(scheme), lineWidth: 1))
                        }
                    }
                    if let gaps = model.readiness?.gaps, !gaps.isEmpty {
                        VStack(alignment: .leading, spacing: Spacing.xsmall) {
                            Text("Not checked").paneFont(.caption, weight: .bold)
                            ForEach(gaps, id: \.self) { gap in
                                Text("\u{2022} \(gap)")
                                    .paneFont(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.top, Spacing.small)
                    }
                    dismissedBlock
                }
                .padding(Spacing.medium)
            }
        }
        .checkPanelWidth(360)
        .composerSurface(.chrome)
    }

    /// Ready means the server's fact-check is current with nothing open, and the
    /// proofreader found nothing
    private var isReady: Bool {
        guard model.readinessPhase == .shown, let r = model.readiness else { return false }
        return r.ready && model.proofIssues.isEmpty
    }

    private var header: some View {
        HStack(spacing: Spacing.medium) {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Text("Ready to publish?").paneFont(.headline)
                Text(statusText)
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Check") { model.runReadiness() }
                .controlSize(.small)
                .disabled(model.isReadinessChecking)
                .help("Fact-check the draft if it changed since the last check, and proofread it")
            Button {
                model.closeReadiness()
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
        switch model.readinessPhase {
        case .idle: return ""
        case .loading: return "Loading…"
        case .checking(let total, let done):
            guard let total else { return "Reading the draft…" }
            return "Checking \(done) of \(total) claims…"
        case .error: return "Failed"
        case .shown:
            if isReady { return "Ready" }
            let open = (model.readiness?.open ?? 0) + model.proofIssues.count
            return "\(open) open"
        }
    }

    @ViewBuilder
    private var dismissedBlock: some View {
        let dismissed = (model.readiness?.issues ?? []).filter(\.dismissed)
        if !dismissed.isEmpty {
            DisclosureGroup("\(dismissed.count) dismissed") {
                VStack(alignment: .leading, spacing: Spacing.xsmall) {
                    ForEach(dismissed) { issue in
                        HStack(alignment: .top) {
                            Text("\u{201C}\(issue.text)\u{201D}")
                                .paneFont(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Restore") { model.setReadinessIssue(issue, dismissed: false) }
                                .controlSize(.small)
                        }
                    }
                }
                .padding(.top, Spacing.xsmall)
            }
            .paneFont(.caption)
            .padding(.top, Spacing.small)
        }
    }
}

private struct ClaimIssueRow: View {
    @Environment(\.colorScheme) private var scheme
    let issue: ReadinessIssue
    let onLocate: () -> Void
    let onApply: () -> Bool
    let onDismiss: () -> Void

    @State private var applied = false
    @State private var applyFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            HStack {
                Text("Fact-check \u{00B7} \(issue.label)")
                    .paneFont(.caption2, weight: .bold)
                    .foregroundStyle(tone.accent)
                Spacer()
                Button(action: onLocate) { Image(systemName: "scope") }
                    .buttonStyle(.borderless).controlSize(.small)
                    .help("Select it in the draft")
                Button("Dismiss", action: onDismiss)
                    .controlSize(.small)
                    .help("Set this aside")
            }
            Text("\u{201C}\(issue.text)\u{201D}")
                .paneFont(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !issue.reason.isEmpty {
                Text(issue.reason)
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let correction = issue.suggestedCorrection {
                HStack(alignment: .top) {
                    Text(correction)
                        .paneFont(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer()
                    if applied {
                        Label("Applied", systemImage: "checkmark")
                            .paneFont(.caption2)
                            .foregroundStyle(.green)
                    } else {
                        Button("Apply") {
                            applied = onApply()
                            applyFailed = !applied
                        }
                        .controlSize(.small)
                        .help("Replace the claim in the draft with this correction")
                    }
                }
                .padding(.leading, Spacing.small)
                .overlay(alignment: .leading) {
                    Rectangle().fill(StatusTone.caution.accent).frame(width: 2)
                }
                if applyFailed {
                    Text("Couldn’t find the claim in the draft. Edit it by hand.")
                        .paneFont(.caption2)
                        .foregroundStyle(.red)
                }
            }
        }
        .padding(Spacing.medium)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(tone.border(scheme), lineWidth: 1))
    }

    private var tone: StatusTone {
        if issue.failed { return .negative }
        switch issue.verdict {
        case "contradicted": return .negative
        case "needs_context": return .caution
        default: return issue.libraryVerdict == "contradicted" ? .caution : .neutral
        }
    }
}
