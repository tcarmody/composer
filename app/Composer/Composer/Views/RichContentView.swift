import AppKit
import SwiftUI
import DPUI

struct RichContentView: NSViewRepresentable {
    @Environment(\.composerTheme) private var theme
    @Environment(\.paneFontScale) private var scale
    let content: String
    var hasCurrentDraft: Bool = false
    var onQuote: ((QuoteKind, String) -> Void)? = nil

    func makeNSView(context: Context) -> IntrinsicTextView {
        let tv = IntrinsicTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.onQuote = onQuote
        tv.hasCurrentDraft = hasCurrentDraft
        applyTheme(to: tv)
        render(into: tv)
        return tv
    }

    func updateNSView(_ tv: IntrinsicTextView, context: Context) {
        tv.onQuote = onQuote
        tv.hasCurrentDraft = hasCurrentDraft
        let themeChanged = tv.lastRenderedTheme != theme
        if themeChanged {
            applyTheme(to: tv)
        }
        if tv.lastRenderedContent != content || themeChanged || tv.lastRenderedScale != scale {
            render(into: tv)
        }
    }

    private func applyTheme(to tv: IntrinsicTextView) {
        tv.textColor = NSColor(theme.textColor)
        tv.linkTextAttributes = [
            .foregroundColor: NSColor(theme.accentColor),
            .cursor: NSCursor.pointingHand,
        ]
    }

    private func render(into tv: IntrinsicTextView) {
        let attr = RichContentRenderer.render(content)
            .applying(textColor: NSColor(theme.textColor))
            .scalingFonts(by: scale)
            .withReadingLineSpacing()
        tv.textStorage?.setAttributedString(attr)
        tv.lastRenderedScale = scale
        tv.lastRenderedContent = content
        tv.lastRenderedTheme = theme
        tv.invalidateIntrinsicContentSize()
    }
}

extension RichContentView {
    /// The font of the first line of `content` and how far below the top of
    /// the view its baseline sits. The text view has no baseline of its own
    /// for SwiftUI to align to, so a bullet beside it needs this to sit on
    /// the first line.
    static func firstLine(of content: String, scale: CGFloat) -> (font: NSFont, baseline: CGFloat)? {
        let attr = RichContentRenderer.render(content).scalingFonts(by: scale).withReadingLineSpacing()
        guard attr.length > 0,
              let font = attr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        else { return nil }
        let storage = NSTextStorage(attributedString: attr)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        guard manager.numberOfGlyphs > 0 else { return nil }
        let line = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let baseline = line.minY + manager.location(forGlyphAt: 0).y
        return (font, baseline)
    }
}

/// Rich text with a bullet that sits on its first line, in the text's own
/// font and size.
struct BulletedRichContent: View {
    @Environment(\.paneFontScale) private var scale
    let content: String
    var hasCurrentDraft: Bool = false
    var onQuote: ((QuoteKind, String) -> Void)? = nil

    var body: some View {
        let line = RichContentView.firstLine(of: content, scale: scale)
        HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
            Text("•")
                .font(line.map { Font($0.font as CTFont) })
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            RichContentView(content: content, hasCurrentDraft: hasCurrentDraft, onQuote: onQuote)
                .alignmentGuide(.firstTextBaseline) { dimensions in
                    line?.baseline ?? dimensions[.top]
                }
        }
    }
}

extension NSAttributedString {
    /// Room between the lines of read-only text. The theme text faces
    /// (Newsreader most of all) set their lines close, which is hard to read
    /// in a long summary. Paragraphs that already carry a line height of
    /// their own, as imported HTML does, are left alone.
    func withReadingLineSpacing(_ fraction: CGFloat = 0.3) -> NSAttributedString {
        guard length > 0 else { return self }
        let mut = NSMutableAttributedString(attributedString: self)
        let full = NSRange(location: 0, length: mut.length)
        mut.enumerateAttribute(.paragraphStyle, in: full, options: []) { value, range, _ in
            let current = value as? NSParagraphStyle
            if let current, current.lineSpacing != 0 || current.lineHeightMultiple != 0
                || current.minimumLineHeight != 0 || current.maximumLineHeight != 0 {
                return
            }
            let style = (current?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            let size = (mut.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)?.pointSize
                ?? NSFont.systemFontSize
            style.lineSpacing = (size * fraction).rounded()
            mut.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return mut
    }
}

private extension NSAttributedString {
    func applying(textColor: NSColor) -> NSAttributedString {
        let mut = NSMutableAttributedString(attributedString: self)
        let full = NSRange(location: 0, length: mut.length)
        mut.enumerateAttribute(.link, in: full, options: []) { link, range, _ in
            guard link == nil else { return }
            mut.removeAttribute(.foregroundColor, range: range)
            mut.addAttribute(.foregroundColor, value: textColor, range: range)
        }
        return mut
    }
}

final class IntrinsicTextView: NSTextView {
    var lastRenderedContent: String?
    var lastRenderedTheme: AppTheme?
    var lastRenderedScale: CGFloat = 1
    var onQuote: ((QuoteKind, String) -> Void)?
    var hasCurrentDraft: Bool = false

    override var intrinsicContentSize: NSSize {
        guard let lm = layoutManager, let tc = textContainer else {
            return super.intrinsicContentSize
        }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(used.height))
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
    }

    override func layout() {
        super.layout()
        invalidateIntrinsicContentSize()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard onQuote != nil, selectedRange().length > 0 else { return menu }
        var idx = 0
        if hasCurrentDraft {
            let appendItem = NSMenuItem(
                title: "Append to Current Draft",
                action: #selector(appendToCurrentDraft(_:)),
                keyEquivalent: ""
            )
            appendItem.target = self
            menu.insertItem(appendItem, at: idx); idx += 1
        }
        let noteItem = NSMenuItem(
            title: "Quote as Note",
            action: #selector(quoteAsNote(_:)),
            keyEquivalent: ""
        )
        noteItem.target = self
        menu.insertItem(noteItem, at: idx); idx += 1
        let draftItem = NSMenuItem(
            title: hasCurrentDraft ? "Quote as New Draft" : "Quote as Draft",
            action: #selector(quoteAsDraft(_:)),
            keyEquivalent: ""
        )
        draftItem.target = self
        menu.insertItem(draftItem, at: idx); idx += 1
        menu.insertItem(.separator(), at: idx)
        return menu
    }

    @objc private func quoteAsNote(_ sender: Any?) {
        emitQuote(.note)
    }

    @objc private func quoteAsDraft(_ sender: Any?) {
        emitQuote(.draft)
    }

    @objc private func appendToCurrentDraft(_ sender: Any?) {
        emitQuote(.appendToDraft)
    }

    private func emitQuote(_ kind: QuoteKind) {
        guard let storage = textStorage else { return }
        let range = selectedRange()
        guard range.length > 0 else { return }
        let text = storage.attributedSubstring(from: range).string
        onQuote?(kind, text)
    }
}
