import AppKit
import SwiftUI
import DPUI

struct FactCheckPanel: View {
    @ObservedObject var model: DraftsModel
    @EnvironmentObject private var app: AppState
    @Environment(\.colorScheme) private var scheme
    var onLocate: (FactCheckClaimState) -> Void
    var onApplyCorrection: (FactCheckClaimState) -> Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                // Plain VStack, not LazyVStack: the claim list is small, and a
                // LazyVStack here self-invalidates its item-phase cache during
                // sizeThatFits (propagate_dirty), causing an infinite relayout loop.
                VStack(alignment: .leading, spacing: Spacing.small) {
                    if case .error(let msg) = model.factCheckPhase {
                        errorBanner(msg)
                    }
                    if model.factCheckClaims.isEmpty,
                       case .done = model.factCheckPhase {
                        Text("No verifiable claims found in this passage.")
                            .paneFont(.caption)
                            .foregroundStyle(.secondary)
                            .padding(Spacing.medium)
                    }
                    if model.factCheckClaims.isEmpty,
                       case .extracting = model.factCheckPhase {
                        HStack(spacing: Spacing.small) {
                            ProgressView().controlSize(.small)
                            Text("Looking for verifiable claims…")
                                .paneFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(Spacing.medium)
                    }
                    ForEach(model.factCheckClaims) { claim in
                        ClaimRow(
                            claim: claim,
                            onLocate: { onLocate(claim) },
                            onApply: { onApplyCorrection(claim) },
                            onOpenItem: { app.openItem(id: $0) }
                        )
                    }
                    if case .done = model.factCheckPhase, !model.factCheckClaims.isEmpty {
                        let n = model.factCheckClaims.count
                        Text("Your library covered \(model.factCheckFoundInLibrary) of \(n) claim\(n == 1 ? "" : "s"); every claim was also checked on the web.")
                            .paneFont(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !model.factCheckUnchecked.isEmpty {
                        uncheckedBox(model.factCheckUnchecked)
                    }
                }
                .padding(Spacing.medium)
            }
        }
        .checkPanelWidth(360)
        .composerSurface(.chrome)
    }

    private var header: some View {
        HStack(spacing: Spacing.medium) {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                Text("Fact-check").paneFont(.headline)
                Text(statusText)
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                model.cancelFactCheck()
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
        switch model.factCheckPhase {
        case .idle:
            return ""
        case .extracting(let sel):
            return sel == nil ? "Reading the draft…" : "Reading the selection…"
        case .verifying:
            let pending = model.factCheckClaims.filter {
                if case .pending = $0.status { return true } else { return false }
            }.count
            return "Verifying \(pending) of \(model.factCheckClaims.count)"
        case .done:
            let n = model.factCheckClaims.count
            return "Done — \(n) claim\(n == 1 ? "" : "s")"
        case .error:
            return "Failed"
        }
    }

    private func uncheckedBox(_ claims: [String]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            Text("\(claims.count) more claim\(claims.count == 1 ? "" : "s") not checked")
                .paneFont(.caption, weight: .bold)
            Text("A check covers the \(model.factCheckClaims.count) most important. Select a passage to check these:")
                .paneFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(claims.enumerated()), id: \.offset) { _, claim in
                Text("\u{2022} \u{201C}\(claim)\u{201D}")
                    .paneFont(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(Spacing.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(StatusTone.neutral.border(scheme), lineWidth: 1))
    }

    private func errorBanner(_ message: String) -> some View {
        Text(message)
            .paneFont(.caption)
            .foregroundStyle(StatusTone.negative.accent)
            .padding(Spacing.medium)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(StatusTone.negative.fill(scheme))
            .cornerRadius(6)
    }
}

private struct ClaimRow: View {
    @Environment(\.paneFontScale) private var paneFontScale
    @Environment(\.colorScheme) private var scheme
    let claim: FactCheckClaimState
    let onLocate: () -> Void
    let onApply: () -> Bool
    let onOpenItem: (String) -> Void

    @State private var applyFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            HStack(alignment: .top, spacing: Spacing.small) {
                badge
                Text("\u{201C}\(claim.claim)\u{201D}")
                    .paneFont(.callout)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                Button(action: onLocate) {
                    Image(systemName: "scope")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Jump to claim in draft")
            }
            switch claim.status {
            case .pending:
                HStack(spacing: Spacing.small) {
                    ProgressView().controlSize(.small)
                    Text("Checking your library and the web…").paneFont(.caption).foregroundStyle(.secondary)
                }
            case .failed(let msg):
                Text(msg)
                    .paneFont(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            case .verified:
                if !claim.explanation.isEmpty {
                    Text(claim.explanation)
                        .paneFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let correction = claim.suggestedCorrection {
                    correctionBlock(correction)
                }
                if !claim.sources.isEmpty {
                    sourceList(Array(claim.sources.prefix(4)))
                        .padding(.top, Spacing.tight)
                }
                if let library = claim.library {
                    libraryBlock(library)
                }
            }
        }
        .padding(Spacing.medium)
        .background(rowBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(borderColor, lineWidth: 1)
        )
    }

    /// What the writer's library says, under the web verdict.
    private func libraryBlock(_ finding: FactCheckLibraryFinding) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            Divider()
            HStack(spacing: Spacing.xsmall) {
                Text("In your library:")
                    .paneFont(.caption, weight: .bold)
                Label(finding.verdict.label, systemImage: finding.verdict.symbol)
                    .paneFont(.caption)
                    .foregroundStyle(tone(for: finding.verdict).accent)
            }
            if !finding.explanation.isEmpty {
                Text(finding.explanation)
                    .paneFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let correction = finding.suggestedCorrection {
                (Text("Your source has: ").foregroundStyle(.orange) + Text(correction))
                    .paneFont(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            sourceList(finding.sources)
        }
        .padding(.top, Spacing.tight)
    }

    private func sourceList(_ sources: [FactCheckSource]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xsmall) {
            ForEach(sources, id: \.id) { source in
                VStack(alignment: .leading, spacing: Spacing.tight) {
                    Button {
                        if let itemId = source.itemId {
                            onOpenItem(itemId)
                        } else if let url = URL(string: source.url) {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        HStack(spacing: Spacing.xsmall) {
                            if source.isLibrary {
                                Image(systemName: "books.vertical")
                                    .accessibilityLabel("Library")
                            }
                            Text(source.title).lineLimit(1)
                        }
                        .paneFont(.caption)
                    }
                    .buttonStyle(.link)
                    .help(source.isLibrary ? "Open this item in the Library" : source.url)
                    if let snippet = source.snippet {
                        Text(source.isLibrary ? "\u{201C}\(snippet)\u{201D}" : snippet)
                            .paneFont(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func tone(for verdict: FactCheckVerdict) -> StatusTone {
        switch verdict {
        case .supported: return .positive
        case .contradicted: return .negative
        case .needsContext: return .caution
        case .unverified: return .neutral
        }
    }

    private func correctionBlock(_ correction: String) -> some View {
        HStack(alignment: .top, spacing: Spacing.small) {
            Rectangle()
                .fill(StatusTone.caution.accent)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: Spacing.xsmall) {
                HStack(spacing: Spacing.small) {
                    Text("Suggested correction")
                        .paneFont(.caption2, weight: .bold)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(correction, forType: .string)
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Copy correction to clipboard")
                    if claim.applied {
                        Label("Applied", systemImage: "checkmark")
                            .paneFont(.caption2)
                            .foregroundStyle(.green)
                            .labelStyle(.titleAndIcon)
                    } else {
                        Button {
                            applyFailed = !onApply()
                        } label: {
                            Text("Apply")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .help("Replace claim text in draft with this correction")
                    }
                }
                Text(correction)
                    .paneFont(.caption)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if applyFailed {
                    Text("Couldn’t find the claim text in the draft. Edit it manually or copy.")
                        .paneFont(.caption2)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var badge: some View {
        let style = badgeStyle
        return Image(systemName: style.symbol)
            .foregroundStyle(style.tone.accent)
            .font(.system(size: 14 * paneFontScale))
            .frame(width: 16 * paneFontScale, height: 16 * paneFontScale)
            .padding(.top, Spacing.tight)
    }

    /// Symbol and tone travel together — the glyph and the hairline around the
    /// row should never disagree about what the verdict was.
    private var badgeStyle: (symbol: String, tone: StatusTone) {
        switch claim.status {
        case .pending: return ("ellipsis.circle", .neutral)
        case .failed: return ("exclamationmark.triangle.fill", .negative)
        case .verified:
            switch claim.verdict {
            case .supported: return ("checkmark.circle.fill", .positive)
            case .contradicted: return ("xmark.octagon.fill", .negative)
            case .needsContext: return ("exclamationmark.triangle.fill", .caution)
            case .unverified, .none: return ("questionmark.circle", .neutral)
            }
        }
    }

    private var borderColor: Color {
        badgeStyle.tone.border(scheme)
    }

    private var rowBackground: Color {
        Color.primary.opacity(0.02)
    }
}
