import SwiftUI

struct AppCommands: Commands {
    @ObservedObject var appState: AppState
    @ObservedObject var fontSizes: PaneFontSizes
    @FocusedValue(\.newItemAction) private var newItemAction
    @FocusedValue(\.refreshAction) private var refreshAction
    @FocusedValue(\.saveAction) private var saveAction
    @FocusedValue(\.deleteAction) private var deleteAction
    @FocusedValue(\.archiveAction) private var archiveAction
    @FocusedValue(\.formatAction) private var formatAction
    @FocusedValue(\.toolsAction) private var toolsAction
    @FocusedValue(\.shareAction) private var shareAction
    @Environment(\.openWindow) private var openWindow

    /// Opens a draft in a window of its own: the Draft pane's draft when asked to move
    /// it and there is one, otherwise a new draft.
    private func openDraftWindow(movingPaneDraft: Bool) {
        Task {
            guard let id = await appState.draftIDForNewWindow(movingPaneDraft: movingPaneDraft) else { return }
            openWindow(id: DraftWindowView.sceneID, value: id)
        }
    }

    /// Text size, per pane. The shortcuts act on the pane last focused or
    /// clicked; the submenu reaches every pane directly.
    @ViewBuilder
    private var textSizeCommands: some View {
        let pane = fontSizes.activePane
        Section("Text Size: \(pane.label)") {
            Button("Bigger") { fontSizes.increase(pane) }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(!fontSizes.canIncrease(pane))
            Button("Smaller") { fontSizes.decrease(pane) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!fontSizes.canDecrease(pane))
            Button("Actual Size") { fontSizes.reset(pane) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(fontSizes.isActualSize(pane))
        }
        Menu("Text Size by Pane") {
            ForEach(FontPane.allCases) { p in
                Menu("\(p.label) (\(Int((fontSizes.scale(for: p) * 100).rounded()))%)") {
                    Button("Bigger") { fontSizes.increase(p) }
                        .disabled(!fontSizes.canIncrease(p))
                    Button("Smaller") { fontSizes.decrease(p) }
                        .disabled(!fontSizes.canDecrease(p))
                    Button("Actual Size") { fontSizes.reset(p) }
                        .disabled(fontSizes.isActualSize(p))
                }
            }
        }
    }

    var body: some Commands {
        // MARK: File

        CommandGroup(replacing: .newItem) {
            Button(newItemAction?.title ?? "New") {
                newItemAction?.perform()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(newItemAction == nil)
            Button("New Draft Window") { openDraftWindow(movingPaneDraft: false) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Open Draft in Window") { openDraftWindow(movingPaneDraft: true) }
                .keyboardShortcut("o", modifiers: [.command, .option])
        }

        CommandGroup(after: .newItem) {
            Divider()
            Button("Save") { saveAction?.perform() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(saveAction == nil || !(saveAction?.isEnabled ?? false))
        }

        // MARK: View — top-level mode switches and panel toggles

        CommandGroup(after: .sidebar) {
            Button(appState.isModeSidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                appState.toggleModeSidebar()
            }
            .keyboardShortcut("s", modifiers: [.control, .option, .command])
            Divider()
            Button("Library") { appState.selectedTab = .library }
                .keyboardShortcut("1", modifiers: .command)
            Button("Collections") { appState.selectedTab = .collections }
                .keyboardShortcut("2", modifiers: .command)
            Button("Notes") { appState.selectedTab = .notes }
                .keyboardShortcut("3", modifiers: .command)
            Button("Drafts") { appState.selectedTab = .drafts }
                .keyboardShortcut("4", modifiers: .command)
            Button("Ask") { appState.selectedTab = .ask }
                .keyboardShortcut("5", modifiers: .command)
            Divider()
            Button("Refresh") {
                refreshAction?.perform()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(refreshAction == nil)
            Divider()
            Button(appState.isDraftPanelVisible ? "Hide Draft Panel" : "Show Draft Panel") {
                appState.toggleDraftPanel()
            }
            .keyboardShortcut("d", modifiers: [.command, .option])
            .disabled(appState.selectedTab == .drafts)
            Divider()
            ForEach(AppState.LayoutPreset.allCases) { preset in
                Button(preset.title) { appState.apply(preset) }
                    .keyboardShortcut(preset.key, modifiers: [.command, .option])
            }
            Divider()
            textSizeCommands
        }

        // MARK: Edit — Archive / Delete focus-aware

        CommandGroup(after: .pasteboard) {
            Divider()
            if let archive = archiveAction {
                Button(archive.title, action: archive.perform)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            if let del = deleteAction {
                Button(del.title, role: .destructive, action: del.perform)
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(!del.isEnabled)
            }
        }

        // MARK: Format — Smart quotes (focus-aware)

        CommandMenu("Format") {
            Button("Convert Straight Quotes to Smart Quotes in Selection") {
                formatAction?.smartQuotes(.selection)
            }
            .disabled(formatAction == nil || !(formatAction?.hasSelection ?? false))
            Button("Convert Straight Quotes to Smart Quotes in Document") {
                formatAction?.smartQuotes(.all)
            }
            .disabled(formatAction == nil)
        }

        // MARK: Tools — Assist + Fact-check (focus-aware to draft editor)

        CommandMenu("Tools") {
            Section("AI Assist") {
                ForEach(DraftAssistAction.allCases, id: \.self) { action in
                    Button(action.label) {
                        toolsAction?.runAssist(action)
                    }
                    .disabled(toolsAction == nil)
                }
            }
            Section("Fact-check") {
                Button("Fact-check Selection") {
                    toolsAction?.runFactCheck(.selection)
                }
                .disabled(toolsAction == nil || !(toolsAction?.hasSelection ?? false))
                Button("Fact-check Entire Draft") {
                    toolsAction?.runFactCheck(.all)
                }
                .disabled(toolsAction == nil)
            }
            Section("Style") {
                Button("Check Style") {
                    toolsAction?.runStyleCheck()
                }
                .disabled(toolsAction == nil)
            }
            Section("History") {
                Button("Show Draft History…") {
                    toolsAction?.showHistory()
                }
                .disabled(toolsAction == nil)
            }
        }

        // MARK: Share — Export drafts

        CommandGroup(after: .saveItem) {
            if let share = shareAction {
                Divider()
                Section("Export") {
                    Button("Export as Markdown…") { share.export(.markdown) }
                    Button("Export as HTML…") { share.export(.html) }
                    Button("Copy HTML to Clipboard") { share.export(.copyHTML) }
                }
            }
        }
    }
}
