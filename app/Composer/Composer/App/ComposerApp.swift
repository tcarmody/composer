import SwiftUI

@main
struct ComposerApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            themed(MainView().trackFocusedFontPane())
                .frame(minWidth: 900, minHeight: 600)
                .onOpenURL { url in appState.open(link: url) }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            AppCommands(appState: appState, fontSizes: appState.fontSizes)
        }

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
                typeface: appState.typeface,
                density: appState.listDensity
            )
    }
}
