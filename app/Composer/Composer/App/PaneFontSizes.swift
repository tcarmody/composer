import AppKit
import SwiftUI

// Per-pane text size. Each pane — the lists, the editor, the side panels —
// keeps its own scale, so a writer can blow up the draft without the list
// columns growing with it. View ▸ Bigger / Smaller / Actual Size (⌘= ⌘- ⌘0)
// act on whichever pane was used last: the one holding keyboard focus, or the
// one last clicked, since panels full of static text never take focus.
//
// macOS ignores `dynamicTypeSize`, so the scale can't ride on Dynamic Type.
// Instead every pane root installs `\.paneFontScale`, and text inside asks for
// its size through `paneFont(_:)`, which multiplies the platform's point size
// for that text style. AppKit text views read the same value: the editors
// magnify their scroll view, read-only views scale their fonts.

/// A region of the window whose text size is set on its own.
enum FontPane: String, CaseIterable, Identifiable, Sendable {
    /// List columns: Library items, Collections, Notes, Drafts.
    case list
    /// The main reading or writing pane: editors, item and collection detail, Ask.
    case editor
    /// Side panels: Style, Fact-check, Ask citations, the Draft panel.
    case sidePanel

    var id: String { rawValue }

    var label: String {
        switch self {
        case .list: return "List"
        case .editor: return "Editor"
        case .sidePanel: return "Side Panel"
        }
    }

    var defaultsKey: String { "fontScale.\(rawValue)" }
}

/// The scale steps offered, the same idea as a browser's zoom levels: even
/// steps near 100%, wider ones further out.
enum FontScaleSteps {
    static let all: [Double] = [0.75, 0.85, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0, 2.5]
    static let actual: Double = 1.0

    static var smallest: Double { all.first! }
    static var largest: Double { all.last! }

    /// The next step above `scale`, or nil at the top.
    static func larger(than scale: Double) -> Double? {
        all.first { $0 > scale + 0.001 }
    }

    /// The next step below `scale`, or nil at the bottom.
    static func smaller(than scale: Double) -> Double? {
        all.last { $0 < scale - 0.001 }
    }

    /// The nearest step, so a stray stored value can't wedge the menu.
    static func clamp(_ scale: Double) -> Double {
        guard scale.isFinite else { return actual }
        return all.min { abs($0 - scale) < abs($1 - scale) }!
    }
}

/// Stores each pane's scale in user defaults and tracks which pane the menu
/// commands act on.
@MainActor
final class PaneFontSizes: ObservableObject {
    @Published private(set) var scales: [FontPane: Double]
    /// The pane the View menu's text-size commands act on.
    @Published var activePane: FontPane = .editor

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded: [FontPane: Double] = [:]
        for pane in FontPane.allCases {
            let stored = defaults.object(forKey: pane.defaultsKey) as? Double
            loaded[pane] = FontScaleSteps.clamp(stored ?? FontScaleSteps.actual)
        }
        self.scales = loaded
    }

    func scale(for pane: FontPane) -> Double {
        scales[pane] ?? FontScaleSteps.actual
    }

    func canIncrease(_ pane: FontPane) -> Bool {
        FontScaleSteps.larger(than: scale(for: pane)) != nil
    }

    func canDecrease(_ pane: FontPane) -> Bool {
        FontScaleSteps.smaller(than: scale(for: pane)) != nil
    }

    func isActualSize(_ pane: FontPane) -> Bool {
        scale(for: pane) == FontScaleSteps.actual
    }

    func increase(_ pane: FontPane) {
        if let next = FontScaleSteps.larger(than: scale(for: pane)) { set(next, for: pane) }
    }

    func decrease(_ pane: FontPane) {
        if let next = FontScaleSteps.smaller(than: scale(for: pane)) { set(next, for: pane) }
    }

    func reset(_ pane: FontPane) {
        set(FontScaleSteps.actual, for: pane)
    }

    private func set(_ scale: Double, for pane: FontPane) {
        scales[pane] = scale
        if scale == FontScaleSteps.actual {
            defaults.removeObject(forKey: pane.defaultsKey)
        } else {
            defaults.set(scale, forKey: pane.defaultsKey)
        }
    }
}

// MARK: - Environment

private struct PaneFontScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    /// The text scale of the pane this view sits in. 1 outside any pane.
    var paneFontScale: CGFloat {
        get { self[PaneFontScaleKey.self] }
        set { self[PaneFontScaleKey.self] = newValue }
    }
}

// MARK: - Pane scope

extension View {
    /// Marks this view as a pane with its own text size: installs the scale
    /// for everything below, and makes this the pane the View menu's
    /// text-size commands act on when it takes focus or a click.
    ///
    /// Don't nest one pane inside another; give sibling regions their own.
    func fontPane(_ pane: FontPane) -> some View {
        modifier(FontPaneScope(pane: pane))
    }
}

private struct FontPaneScope: ViewModifier {
    @EnvironmentObject private var sizes: PaneFontSizes
    let pane: FontPane

    func body(content: Content) -> some View {
        let scale = CGFloat(sizes.scale(for: pane))
        content
            .environment(\.paneFontScale, scale)
            // Text with no font of its own starts at body size.
            .font(scale == 1 ? .body : .system(size: Font.TextStyle.body.macPointSize * scale))
            .focusedValue(\.fontPane, pane)
            // Panels of static text never take keyboard focus, so a click
            // counts too. AppKit views (lists, text views) swallow the click
            // before SwiftUI sees it, but they take focus, which the window
            // root reports through `trackFocusedFontPane()`.
            .simultaneousGesture(TapGesture().onEnded {
                if sizes.activePane != pane { sizes.activePane = pane }
            })
    }
}

extension View {
    /// Follows keyboard focus into panes. Call once, at the window root.
    func trackFocusedFontPane() -> some View {
        modifier(FocusedFontPaneTracker())
    }
}

private struct FocusedFontPaneTracker: ViewModifier {
    @EnvironmentObject private var sizes: PaneFontSizes
    @FocusedValue(\.fontPane) private var focusedPane

    func body(content: Content) -> some View {
        content.onChange(of: focusedPane) { _, pane in
            if let pane, sizes.activePane != pane { sizes.activePane = pane }
        }
    }
}

// MARK: - Scaled fonts

extension Font.TextStyle {
    /// The point size macOS gives each text style.
    var macPointSize: CGFloat {
        switch self {
        case .largeTitle: return 26
        case .title: return 22
        case .title2: return 17
        case .title3: return 15
        case .headline: return 13
        case .subheadline: return 11
        case .body: return 13
        case .callout: return 12
        case .footnote: return 10
        case .caption: return 10
        case .caption2: return 10
        @unknown default: return 13
        }
    }
}

extension View {
    /// A text style scaled to the enclosing pane's text size.
    func paneFont(
        _ style: Font.TextStyle,
        weight: Font.Weight? = nil,
        design: Font.Design? = nil
    ) -> some View {
        modifier(PaneStyleFont(style: style, weight: weight, design: design))
    }

    /// The app typeface at `size` points, scaled to the enclosing pane.
    func paneTypeface(size: CGFloat, weight: Font.Weight? = nil) -> some View {
        modifier(PaneTypefaceFont(size: size, weight: weight))
    }
}

private struct PaneStyleFont: ViewModifier {
    @Environment(\.paneFontScale) private var scale
    let style: Font.TextStyle
    let weight: Font.Weight?
    let design: Font.Design?

    func body(content: Content) -> some View {
        content.font(Self.font(style: style, weight: weight, design: design, scale: scale))
    }

    static func font(style: Font.TextStyle, weight: Font.Weight?, design: Font.Design?, scale: CGFloat) -> Font {
        var font: Font
        if scale == 1 {
            // At actual size keep the semantic style, exactly as before.
            font = .system(style, design: design)
        } else {
            let base: Font.Weight? = style == .headline ? .bold : nil
            font = .system(size: style.macPointSize * scale, weight: weight ?? base ?? .regular, design: design ?? .default)
        }
        if let weight { font = font.weight(weight) }
        return font
    }
}

private struct PaneTypefaceFont: ViewModifier {
    @Environment(\.paneFontScale) private var scale
    @Environment(\.composerTypeface) private var typeface
    let size: CGFloat
    let weight: Font.Weight?

    func body(content: Content) -> some View {
        let font = typeface.font(size: size * scale)
        content.font(weight.map { font.weight($0) } ?? font)
    }
}

extension NSAttributedString {
    /// Every font in the string resized by `scale`. Used by read-only AppKit
    /// text views, whose fonts come from the renderer at fixed sizes.
    func scalingFonts(by scale: CGFloat) -> NSAttributedString {
        guard scale != 1, length > 0 else { return self }
        let mut = NSMutableAttributedString(attributedString: self)
        let full = NSRange(location: 0, length: mut.length)
        mut.enumerateAttribute(.font, in: full, options: []) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let resized = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font
            mut.addAttribute(.font, value: resized, range: range)
        }
        return mut
    }
}

/// A scroll view that zooms its document by `magnification` and keeps the
/// document as wide as the visible area, so text rewraps instead of running
/// off the right edge. Editors zoom this way rather than resizing their fonts,
/// which would leak into the saved text.
final class ZoomingScrollView: NSScrollView {
    override var magnification: CGFloat {
        didSet { fitDocumentWidth() }
    }

    override func tile() {
        super.tile()
        fitDocumentWidth()
    }

    private func fitDocumentWidth() {
        guard let doc = documentView else { return }
        let width = contentView.bounds.width
        if abs(doc.frame.width - width) > 0.5 {
            doc.setFrameSize(NSSize(width: width, height: doc.frame.height))
        }
    }

    /// The same text-view setup as `NSTextView.scrollableTextView()`, in a
    /// zooming scroll view.
    static func scrollableTextView() -> ZoomingScrollView {
        let scroll = ZoomingScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        let tv = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        scroll.documentView = tv
        return scroll
    }
}
