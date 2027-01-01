import AppKit
import Foundation
import Testing

@testable import Composer

@Suite struct RepeatedTitleTests {
    @Test func dropsTheArticlesOwnHTMLHeadline() {
        let html = "<p>News</p><h1 class=\"t\">Someone may have proved part of the &quot;grand unified theory&quot; with AI</h1><p>Body</p>"
        let out = RichContentRenderer.removingRepeatedTitle(
            from: html, title: "Someone may have proved part of the \"grand unified theory\" with AI")
        #expect(out == "<p>News</p><p>Body</p>")
    }

    @Test func dropsAMarkdownHeadline() {
        let markdown = "# Same Words Here\n\nBody text.\n\n## Background\n"
        let out = RichContentRenderer.removingRepeatedTitle(from: markdown, title: "Same words here")
        #expect(out == "\nBody text.\n\n## Background\n")
    }

    @Test func keepsOtherHeadings() {
        let html = "<h2>Background</h2><p>Body</p>"
        #expect(RichContentRenderer.removingRepeatedTitle(from: html, title: "A study of results") == html)
        let markdown = "## Background\n\nBody"
        #expect(RichContentRenderer.removingRepeatedTitle(from: markdown, title: "A study of results") == markdown)
    }
}

@Suite @MainActor struct ReadingLineSpacingTests {
    @Test func plainParagraphsGetLineSpacing() throws {
        let text = NSAttributedString(string: "A summary.", attributes: [.font: NSFont.systemFont(ofSize: 20)])
        let spaced = text.withReadingLineSpacing()
        let style = try #require(spaced.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.lineSpacing == 6)
    }

    @Test func paragraphsWithTheirOwnLineHeightAreLeftAlone() throws {
        let own = NSMutableParagraphStyle()
        own.minimumLineHeight = 30
        let text = NSAttributedString(
            string: "Imported.", attributes: [.font: NSFont.systemFont(ofSize: 20), .paragraphStyle: own])
        let style = try #require(
            text.withReadingLineSpacing().attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.lineSpacing == 0)
    }
}
