import AppKit

/// The editor's text view. A cited quote dropped or pasted as Markdown (what DataPoints
/// puts on the pasteboard when a selection is dragged out of an article) arrives as a
/// formatted blockquote with its attribution, not as literal `>` lines.
final class QuoteAwareTextView: NSTextView {
    /// Told about each cited quote dropped or pasted, with its Markdown, so the draft
    /// can add the article to its Sources.
    var onCitedQuote: ((String) -> Void)?

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if isRichText, let text = pboard.string(forType: .string), QuotePrefill.isCitedQuote(text) {
            insertCitedQuote(text)
            onCitedQuote?(text)
            return true
        }
        return super.readSelection(from: pboard, type: type)
    }

    private func insertCitedQuote(_ markdown: String) {
        let range = selectedRange()
        let existing = string as NSString
        // A blockquote is a paragraph of its own: break the line it lands in.
        let startsParagraph = range.location == 0
            || existing.character(at: range.location - 1) == 0x0A
        let endsParagraph = NSMaxRange(range) >= existing.length
            || existing.character(at: NSMaxRange(range)) == 0x0A
        var block = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        if !startsParagraph { block = "\n" + block }
        if !endsParagraph { block += "\n" }
        insertText(MarkdownConverter.attributedString(from: block), replacementRange: range)
    }
}
