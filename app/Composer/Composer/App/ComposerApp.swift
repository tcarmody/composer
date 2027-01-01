import SwiftUI
import DPUI

@main
struct ComposerApp: App {
    @StateObject private var appState = AppState()

    init() {
        // EB Garamond and Courier Prime ship inside DPUI, not macOS.
        BundledFont.registerAll()
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            // ComposerLinkHandler reads AppState from the environment, so it sits
            // inside themed(...), which provides it; outside, SwiftUI stops the app.
            themed(
                MainView().trackFocusedFontPane()
                    // The minimum width follows the panes shown (MainView.PaneMinimum).
                    .frame(minHeight: 600)
                    .modifier(ComposerLinkHandler())
            )
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            AppCommands(appState: appState, fontSizes: appState.fontSizes)
        }

        // A draft in its own window. Keyed by the draft's id, so asking for a draft
        // that is already open surfaces its window.
        WindowGroup("Draft", id: DraftWindowView.sceneID, for: String.self) { $draftID in
            themed(DraftWindowView(draftID: draftID, api: appState.api).trackFocusedFontPane())
                .frame(minWidth: 480, minHeight: 400)
        }
        .defaultSize(width: 720, height: 800)
        .windowToolbarStyle(.unified)
        // composer:// links belong to the main window; without this a link could
        // open an empty draft window to receive it.
        .handlesExternalEvents(matching: [])

        Settings {
            themed(SettingsView())
        }
    }

    /// Every scene gets the same state and the same appearance tokens.
    /// Settings is a sibling scene, not a child of the main window, so it
    /// inherits nothing on its own.
    ///
    /// The tokens don't change a window's light/dark appearance or accent:
    /// `composerSurface` applies a palette to the article, editor and list
    /// it paints, and window chrome stays on the system look.
    private func themed<Content: View>(_ content: Content) -> some View {
        content
            .environmentObject(appState)
            .environmentObject(appState.fontSizes)
            .composerAppearance(
                theme: appState.theme,
                typeface: appState.effectiveTypeface,
                typeTheme: appState.typeTheme,
                density: appState.listDensity
            )
    }
}

/// Receives `composer://` links in the main window. `draft` opens a draft in a window of
/// its own, which needs the scene's `openWindow`; the rest go to `AppState`.
private struct ComposerLinkHandler: ViewModifier {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
        .onChange(of: appState.draftWindowToSurface) { _, id in
            guard let id else { return }
            appState.draftWindowToSurface = nil
            // Opening a draft that has a window brings that window forward.
            openWindow(id: DraftWindowView.sceneID, value: id)
        }
        .onOpenURL { url in
            if AppState.isDraftWindowLink(url) {
                Task {
                    guard let id = await appState.draftIDForDraftWindowLink() else { return }
                    openWindow(id: DraftWindowView.sceneID, value: id)
                    // DataPoints' Quoting and Writing layouts tile the two
                    // apps: it takes the left of the screen, the draft the rest.
                    if let share = WindowLayout.share(for: url) { appState.tile(draftWindow: id, share: share) }
                }
            } else {
                appState.open(link: url)
            }
        }
    }
}
