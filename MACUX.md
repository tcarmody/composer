# Composer — Mac app decisions

The Mac UI, UX, and accessibility rules Composer follows are in the shared guide,
[datapoints-common/docs/MACUX.md](https://github.com/tcarmody/datapoints-common/blob/main/docs/MACUX.md)
(`../datapoints-common/docs/MACUX.md` beside this checkout). **Read it before adding a
window, sheet, panel, menu, toolbar, or control.** This file holds only what is
particular to Composer: where things live and the decisions already made. Change a
general rule in the shared guide, not here.

Composer is Mac-first: the SwiftUI app in [app/Composer/](app/Composer/) leads, and the
React web app in [web/](web/) follows it.

## Deployment target

macOS **14.0** ([project.yml](app/Composer/project.yml), [Package.swift](app/Composer/Package.swift)),
not 26. Guard newer SwiftUI APIs with `@available(macOS 15, *)` or
`@available(macOS 26, *)` and give them a fallback; Liquid Glass applies only on macOS 26,
and the app must still look right on 14–25.

## Window and modes

- **One main window.** Composer is a workbench, not a document app: one `WindowGroup`
  holding `MainView`, with the mode in `app.selectedTab`. Don't add
  `WindowGroup(for: URL.self)` for items, notes, or drafts unless tear-off windows are asked
  for. Minimum size 900×600 ([ComposerApp.swift](app/Composer/Composer/App/ComposerApp.swift)).
- **Five modes**, `NavTab` in [AppState.swift](app/Composer/Composer/App/AppState.swift):
  Library, Collections, Notes, Drafts, Ask. Their `systemImage` values are the symbols to use
  wherever a mode is referenced. The mode picker is a segmented `Picker` in the `.principal`
  toolbar placement; keep `.principal` for it.
- **Layout:** `MainView` is an `HSplitView` of the mode area and the draft side panel. Library
  and Notes use a list/detail split inside their mode. The side panel carries an editor, so it
  is wider than a navigation sidebar: min 320, max 800, its width in
  `@AppStorage("draftPanelWidth")` and its visibility in `AppState.isDraftPanelVisible`.
  Nothing in the panel may need more than 320 pt: a row that does widens the editor with it,
  and the draft's text wraps past the panel's edges. So the panel's title bar takes a second
  row when one doesn't fit, and the check panels (Fact-check, Ready, Style) sit under the
  editor there instead of beside it.
- **Status:** the stale-backend banner in `MainView` is the pattern for a lasting warning, an
  in-app bar rather than the window subtitle. The draft and note editors should set
  `isDocumentEdited` while they hold unsaved changes.

## Menus and shortcuts

All in [AppCommands.swift](app/Composer/Composer/App/AppCommands.swift).

| Chord | Action |
|---|---|
| ⌘N | New: a note, draft, or collection, by the focused surface (`newItemAction`) |
| ⌘S | Save the focused editor |
| ⌘1–⌘5 | The five modes; reserved for them |
| ⌘R | Refresh the focused list |
| ⌥⌘D | Show or hide the draft side panel |
| ⇧⌘E | Archive the focused item |
| ⌘⌫ | Delete the focused object |
| ⌘= / ⌘- / ⌘0 | Text size |

Focus-aware commands (`newItemAction`, `refreshAction`, the panel toggle) are disabled, not
hidden, when the focused surface has nothing to offer. The library list's row context menu
([ItemListView.swift](app/Composer/Composer/Views/Library/ItemListView.swift)) is the model for
context menus.

## Settings

A `TabView` of five panes, General, AI, Appearance, Editor, and Style, at 520×540, with the
last pane kept in `@AppStorage("settingsSelectedTab")`
([SettingsView.swift](app/Composer/Composer/Views/SettingsView.swift)). The API key and LLM key
fields have Save buttons (the shared guide's exception for secrets); everything else commits
at once. General also holds the Google Docs sign-in. The reindex progress in the AI pane is the
pattern for inline progress: idle, running, done, and error.

## Search and Ask

`.searchable` filters the Library, Collections, Notes, and Drafts lists. Ask is a chat with
retrieval, so its input is a composer, not `.searchable`.

## Themes and color

The default **Auto** theme uses system colors and must keep doing so. The named palettes in
[Appearance.swift](app/Composer/Composer/Models/Appearance.swift), Manuscript, Noir, Ember,
Forest, Ocean, and Midnight, opt out of system appearance on purpose, but only on the surfaces
`composerSurface` paints: the article, the editor and its bars, and the lists. Window chrome (title
bar, toolbar, sidebar, Settings) keeps the system appearance and the user's accent colour, so a
theme never sets `NSApp.appearance` or tints the window root. Inside those surfaces they remix the
accent and must leave destructive actions on the system red. They are hand-picked, so each needs a WCAG AA
contrast check of its `text` and `secondary` colors, and ideally Increase Contrast variants.
The health badge pairs its colored dot with text; new status indicators need text or a symbol
too.

## Accessibility status

Most icon-only controls carry both `.help` and `.accessibilityLabel` (52 tooltips, 43 labels
as of December 2026). When touching a view, add the label wherever only the tooltip is there,
and combine composite rows (library items, Ask's citations) with
`accessibilityElement(children: .combine)`.

## Feature symbols

There is no AI mark: no `sparkles`. Each model-backed feature shows the SF Symbol for what it
does, from [FeatureSymbol.swift](app/Composer/Composer/App/FeatureSymbol.swift) (the table is in
datapoints-common `docs/UI-LANGUAGE.md`, principle 6). Where a surface must say that text came from
a model, it says so in words with a quiet "Generated" badge.
