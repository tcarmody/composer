import SwiftUI
import DPUI

/// The left-hand source list: Composer's modes, grouped the way DataPoints
/// groups its sidebar, with backend health in the footer where DataPoints
/// shows server status. It replaces the segmented mode picker that used to
/// sit in the toolbar (MACUX.md: sidebars carry navigation). See
/// datapoints-common docs/UI-LANGUAGE.md.
struct ModeSidebar: View {
    @EnvironmentObject private var app: AppState

    private var selection: Binding<NavTab?> {
        Binding(
            get: { app.selectedTab },
            set: { if let tab = $0 { app.selectedTab = tab } }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            List(selection: selection) {
                Section("Research") {
                    row(.library)
                    row(.collections)
                }
                Section("Writing") {
                    row(.notes)
                    row(.drafts)
                }
                Section("Ask") {
                    row(.ask)
                }
            }
            .listStyle(.sidebar)
            .accessibilityLabel("Modes")

            HStack {
                HealthBadge(status: app.health)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.medium)
            .padding(.vertical, Spacing.small)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private func row(_ tab: NavTab) -> some View {
        Label(tab.rawValue, systemImage: tab.systemImage)
            .tag(tab)
            .help("\(tab.rawValue) (⌘\(tab.shortcutDigit))")
    }
}

extension NavTab {
    /// The ⌘-digit that selects this mode (View menu).
    var shortcutDigit: Int {
        (NavTab.allCases.firstIndex(of: self) ?? 0) + 1
    }
}
