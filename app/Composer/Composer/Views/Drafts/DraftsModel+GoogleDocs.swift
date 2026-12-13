import AppKit
import Foundation

/// Send to Google Docs.
///
/// The backend sends the saved draft, so a send saves first. The first send makes a Doc in the
/// "Composer drafts" folder and opens it; a later one asks before replacing that Doc's text.
/// If Composer isn't signed in to Google, the consent page opens in the browser, and the send
/// carries on once the backend reports the sign-in finished.
extension DraftsModel {
    /// How long to wait for the browser sign-in before giving up
    private static let signInWait: Duration = .seconds(180)

    var isSendingToGoogleDocs: Bool {
        googleDocsPhase == .sending || googleDocsPhase == .signingIn
    }

    func sendToGoogleDocs(replace: Bool = false) {
        Task { [weak self] in await self?.sendToGoogleDocsNow(replace: replace) }
    }

    func cancelGoogleDocs() {
        googleDocsPhase = .idle
    }

    func openGoogleDoc(_ urlString: String?) {
        guard let urlString, let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    private func sendToGoogleDocsNow(replace: Bool, afterSignIn: Bool = false) async {
        guard case .editing(let draft, _, _) = editorState else { return }
        if isDirty { await saveNow() }
        googleDocsPhase = .sending
        do {
            let updated = try await api.sendDraftToGoogleDocs(id: draft.id, replace: replace)
            if case .editing(let current, let attributed, let markdown) = editorState, current.id == updated.id {
                var kept = current
                kept.googleDocId = updated.googleDocId
                kept.googleDocUrl = updated.googleDocUrl
                editorState = .editing(kept, attributed, markdown)
            }
            googleDocsPhase = .idle
            openGoogleDoc(updated.googleDocUrl)
        } catch {
            guard let detail = GoogleErrorDetail.from(error) else {
                googleDocsPhase = .error(error.localizedDescription)
                return
            }
            switch detail.code {
            case "google_doc_exists":
                googleDocsPhase = .confirmReplace(url: detail.url)
            case "google_sign_in_needed" where !afterSignIn:
                await signInThenSend(replace: replace)
            default:
                googleDocsPhase = .error(detail.message)
            }
        }
    }

    @MainActor
    private func signInThenSend(replace: Bool) async {
        googleDocsPhase = .signingIn
        do {
            NSWorkspace.shared.open(try await api.googleSignIn())
            let deadline = ContinuousClock.now + Self.signInWait
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .seconds(2))
                guard googleDocsPhase == .signingIn else { return }   // cancelled
                if try await api.googleStatus().connected {
                    await sendToGoogleDocsNow(replace: replace, afterSignIn: true)
                    return
                }
            }
            googleDocsPhase = .error("Google sign-in didn't finish. Try Send to Google Docs again.")
        } catch {
            googleDocsPhase = .error(GoogleErrorDetail.from(error)?.message ?? error.localizedDescription)
        }
    }
}
