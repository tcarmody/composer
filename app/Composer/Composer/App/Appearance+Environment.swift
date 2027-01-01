import AppKit
import SwiftUI
import DPUI

// Appearance tokens reach every surface through the environment instead of
// each view reaching into AppState for `app.theme` / `app.typeface`. MainView
// installs them once at the root; everything below inherits. That's the fix
// for palettes and typefaces that used to land on the reading panes only,
// leaving the lists, Ask, and Collections on system defaults.

// MARK: - Environment plumbing

private struct ComposerThemeKey: EnvironmentKey {
    static let defaultValue: AppTheme = .auto
}

private struct ComposerTypefaceKey: EnvironmentKey {
    static let defaultValue: AppTypeface = .theme
}

private struct ComposerTypeThemeKey: EnvironmentKey {
    static let defaultValue: TypeTheme = .default
}

private struct ComposerDensityKey: EnvironmentKey {
    static let defaultValue: ListDensity = .comfortable
}

extension EnvironmentValues {
    var composerTheme: AppTheme {
        get { self[ComposerThemeKey.self] }
        set { self[ComposerThemeKey.self] = newValue }
    }

    var composerTypeface: AppTypeface {
        get { self[ComposerTypefaceKey.self] }
        set { self[ComposerTypefaceKey.self] = newValue }
    }

    var composerTypeTheme: TypeTheme {
        get { self[ComposerTypeThemeKey.self] }
        set { self[ComposerTypeThemeKey.self] = newValue }
    }

    var composerDensity: ListDensity {
        get { self[ComposerDensityKey.self] }
        set { self[ComposerDensityKey.self] = newValue }
    }
}

extension View {
    /// Installs the palette, typeface, and list density for everything below.
    /// Call this once, at the window root. It only publishes the tokens;
    /// `composerSurface` is what paints.
    func composerAppearance(
        theme: AppTheme,
        typeface: AppTypeface,
        typeTheme: TypeTheme = .default,
        density: ListDensity
    ) -> some View {
        self
            .environment(\.composerTheme, theme)
            .environment(\.composerTypeface, typeface)
            .environment(\.composerTypeTheme, typeTheme)
            .environment(\.composerDensity, density)
        // No `.tint` and no appearance override here. A theme paints the
        // article, the editor and the lists (`composerSurface`); the title
        // bar, toolbar, sidebar and Settings stay on the system appearance
        // and the user's accent colour (datapoints-common docs/UI-LANGUAGE.md).
    }
}

// MARK: - Surfaces

/// What a surface is for. Decides how much of the palette it takes on — a
/// list has to keep system selection and label colors working, an article
/// body doesn't.
enum ComposerSurfaceRole {
    /// Article bodies and editor canvases. Opaque by design.
    case reading
    /// Lists, sidebars, transient panels.
    case list
    /// Title bars and formatting toolbars, which read as chrome rather than body.
    case chrome
}

extension View {
    /// Paints a surface in the current palette.
    func composerSurface(_ role: ComposerSurfaceRole) -> some View {
        modifier(ComposerSurface(role: role))
    }
}

private struct ComposerSurface: ViewModifier {
    @Environment(\.composerTheme) private var theme
    @Environment(\.colorScheme) private var systemScheme
    let role: ComposerSurfaceRole

    func body(content: Content) -> some View {
        let fill = theme.fill(for: role)
        // A List paints its own backdrop, so the palette only shows through
        // once that's out of the way — but only bother when we actually have
        // a fill, or Auto would leave the list transparent over the window.
        return content
            .modifier(ComposerScrollBackground(hidden: role == .list && fill != nil))
            .background {
                if let fill { fill }
            }
            .modifier(ComposerForeground(theme: theme, role: role))
            // The palette's light/dark choice and accent stop at the surface
            // it paints. A dark palette under a light system flips the
            // controls inside this surface and nothing outside it.
            .tint(theme.accentColor)
            .environment(\.colorScheme, theme.colorScheme ?? systemScheme)
    }
}

private struct ComposerScrollBackground: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}

/// Reading and chrome surfaces pin their own ink. Lists deliberately don't —
/// forcing a foreground style on rows fights List's selection highlight, so
/// they rely on `AppTheme.colorScheme` flipping the system label colors.
private struct ComposerForeground: ViewModifier {
    let theme: AppTheme
    let role: ComposerSurfaceRole

    func body(content: Content) -> some View {
        switch role {
        case .reading, .chrome:
            content.foregroundStyle(theme.textColor, theme.secondaryTextColor)
        case .list:
            content
        }
    }
}

extension AppTheme {
    /// `nil` means "paint nothing" — let the window material show through.
    /// Auto defers on lists and panels so sidebar vibrancy survives.
    func fill(for role: ComposerSurfaceRole) -> Color? {
        switch role {
        case .reading:
            // macOS 26 renders its own material behind window content and
            // floats the toolbar over it. An opaque paint on the root blocks
            // that, so Auto — the theme with no opinion of its own — steps out
            // of the way. Named palettes still paint: opting out of the system
            // appearance is the entire point of picking one.
            if self == .auto, #available(macOS 26, *) { return nil }
            return backgroundColor
        case .list:
            return self == .auto ? nil : backgroundColor
        case .chrome:
            return chromeBackground
        }
    }

    /// Dark palettes have to switch the control stack inside the surfaces
    /// they paint, not just the backgrounds — otherwise system label,
    /// selection, and control colors resolve against the wrong appearance
    /// and lists go unreadable. `composerSurface` applies it per surface;
    /// it is never applied to the window or to `NSApp`, so window chrome
    /// keeps the system appearance.
    var colorScheme: ColorScheme? { palette.colorScheme }
}

// MARK: - Spacing and status tones

// `Spacing` (a 4pt grid, with `tight` as the one half-step for control
// interiors) and `StatusTone` (accent, wash and hairline per appearance) live
// in DPUI (datapoints-common), shared with DataPoints. Tones read
// `\.colorScheme`, which the theme drives via `AppTheme.colorScheme`, so a
// dark palette gets the dark treatment even under a light system.

// MARK: - Type roles

extension AppTypeface {
    /// The title line of a row in Library, Notes, Drafts, and Collections.
    var rowTitle: Font { self == .theme ? font(size: 13, title: true) : font(size: 13).weight(.medium) }

    /// Body copy in article and transcript views.
    var readingBody: Font { font(size: 14) }
}
