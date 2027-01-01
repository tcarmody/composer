import Foundation
import Testing
import AppKit
import DPUI

@testable import Composer

// The shared UI language with DataPoints (datapoints-common docs/UI-LANGUAGE.md):
// row meta lines and the composer:// links DataPoints opens.

private func summary(url: String?, author: String?, source: String = "datapoints") throws -> ItemSummary {
    let fields: [String: Any?] = [
        "id": "cmp-item-1", "source": source, "url": url, "title": "T", "author": author,
        "published_at": nil, "promoted_at": "2026-12-13 12:00:00", "summary": nil,
        "key_points": [String](), "keywords": [String](), "archived_at": nil,
    ]
    let json = try JSONSerialization.data(withJSONObject: fields.mapValues { $0 ?? NSNull() })
    return try JSONDecoder().decode(ItemSummary.self, from: json)
}

@Suite("Shared UI language")
struct SharedLanguageTests {
    @Test("A row's origin is the article's host, without www")
    func originIsHost() throws {
        #expect(try summary(url: "https://www.stratechery.com/2026/x", author: "Ben").originLabel == "stratechery.com")
    }

    @Test("Without a URL the origin falls back to author, then source")
    func originFallsBack() throws {
        #expect(try summary(url: nil, author: "Ben Thompson").originLabel == "Ben Thompson")
        #expect(try summary(url: nil, author: nil, source: "manual").originLabel == "manual")
    }

    @Test("composer://item/<id> opens that item; other links are ignored")
    func parsesItemLinks() throws {
        #expect(AppState.itemID(fromLink: try #require(URL(string: "composer://item/cmp-item-abc"))) == "cmp-item-abc")
        #expect(AppState.itemID(fromLink: try #require(URL(string: "composer://draft/abc"))) == nil)
        #expect(AppState.itemID(fromLink: try #require(URL(string: "https://item/abc"))) == nil)
        #expect(AppState.itemID(fromLink: try #require(URL(string: "composer://item/"))) == nil)
    }

    @Test("composer://quote carries a passage and its source")
    func parsesQuoteLinks() throws {
        var parts = URLComponents()
        parts.scheme = "composer"
        parts.host = "quote"
        parts.queryItems = [
            URLQueryItem(name: "text", value: "First line.\nSecond & third?"),
            URLQueryItem(name: "url", value: "https://www.example.com/a?b=1&c=2"),
            URLQueryItem(name: "title", value: "A Title"),
            URLQueryItem(name: "item", value: "cmp-item-abc"),
        ]
        let link = try #require(parts.url)
        let quote = try #require(QuoteLink(url: link))
        #expect(quote.text == "First line.\nSecond & third?")
        #expect(quote.source.url == "https://www.example.com/a?b=1&c=2")
        #expect(quote.source.title == "A Title")
        #expect(quote.source.itemId == "cmp-item-abc")
        #expect(quote.source.author == nil)
        let body = QuotePrefill.build(selection: quote.text, source: quote.source)
        #expect(body == "> First line.\n> Second & third?\n\n— [example.com](https://www.example.com/a?b=1&c=2)\n\n")
    }

    @Test("A quote link needs text, and cites only web links")
    func rejectsBadQuoteLinks() throws {
        func link(_ string: String) throws -> URL { try #require(URL(string: string)) }
        #expect(QuoteLink(url: try link("composer://quote")) == nil)
        #expect(QuoteLink(url: try link("composer://quote?text=%20")) == nil)
        #expect(QuoteLink(url: try link("composer://item/abc?text=x")) == nil)
        let localURL = try link("composer://quote?text=x&url=file:///etc/hosts")
        let local = try #require(QuoteLink(url: localURL))
        #expect(local.source.url == nil)
        let long = String(repeating: "a", count: QuoteLink.maxLength + 50)
        let longURL = try link("composer://quote?text=\(long)")
        let cut = try #require(QuoteLink(url: longURL))
        #expect(cut.text.count == QuoteLink.maxLength)
    }

    @Test("A cited quote is recognised by its shape")
    func recognisesCitedQuotes() {
        let source = QuoteSource(title: "T", author: nil, url: "https://example.com/a", publishedAt: nil, itemId: nil)
        #expect(QuotePrefill.isCitedQuote(QuotePrefill.build(selection: "One.\nTwo.", source: source)))
        #expect(QuotePrefill.isCitedQuote("> One.\n> Two.\n\n— [example.com](https://example.com/a)\n"))
        #expect(!QuotePrefill.isCitedQuote("> A quote with no attribution"))
        #expect(!QuotePrefill.isCitedQuote("Plain text\n\n— someone"))
        #expect(!QuotePrefill.isCitedQuote("> One.\nnot quoted\n— x"))
        #expect(!QuotePrefill.isCitedQuote(""))
    }

    @Test("A source's favicon comes from its site")
    func faviconURL() {
        #expect(FaviconView.iconURL(forPage: "https://www.example.com/a/b?c=1")?.absoluteString == "https://www.example.com/favicon.ico")
        #expect(FaviconView.iconURL(forPage: "file:///etc/hosts") == nil)
        #expect(FaviconView.iconURL(forPage: nil) == nil)
    }

    @Test("composer://draft asks for the draft window")
    func recognisesDraftWindowLinks() throws {
        func link(_ string: String) throws -> URL { try #require(URL(string: string)) }
        #expect(AppState.isDraftWindowLink(try link("composer://draft")))
        #expect(!AppState.isDraftWindowLink(try link("composer://item/abc")))
        #expect(!AppState.isDraftWindowLink(try link("https://draft")))
    }
}

@Suite("Layout presets")
struct WindowLayoutTests {
    @Test("Quoting puts the last divider halfway, Writing at a third")
    func dividerPositions() {
        #expect(WindowLayout.lastDividerPosition(total: 1001, divider: 1, fraction: 0.5) == 500)
        #expect(WindowLayout.lastDividerPosition(total: 901, divider: 1, fraction: 2.0 / 3.0) == 300)
    }

    @Test("The draft window takes the right-hand share of the screen")
    func draftFrame() {
        let visible = CGRect(x: 0, y: 25, width: 1500, height: 900)
        #expect(WindowLayout.draftFrame(in: visible, share: .half) == CGRect(x: 750, y: 25, width: 750, height: 900))
        #expect(WindowLayout.draftFrame(in: visible, share: .twoThirds) == CGRect(x: 500, y: 25, width: 1000, height: 900))
    }

    @Test("A draft link may ask for a share")
    func shareFromLink() throws {
        #expect(WindowLayout.share(for: try #require(URL(string: "composer://draft?tile=half"))) == .half)
        #expect(WindowLayout.share(for: try #require(URL(string: "composer://draft?tile=twoThirds"))) == .twoThirds)
        #expect(WindowLayout.share(for: try #require(URL(string: "composer://draft"))) == nil)
    }
}

@Suite("One home per draft")
@MainActor
struct DraftHomeTests {
    @Test("A draft open in its own window isn't opened again in the main window")
    func windowedDraftStaysInItsWindow() throws {
        let model = DraftsModel(api: APIClient(baseURL: URL(string: "http://127.0.0.1:9")))
        var surfaced: [String] = []
        model.openElsewhere = { id in
            surfaced.append(id)
            return id == "in-window"
        }
        model.select("in-window")
        #expect(surfaced == ["in-window"])
        #expect(model.selectedId == nil)
    }
}

@Suite("Window title and status")
struct DraftStatusLineTests {
    @Test("The subtitle gives saved state, words and sources")
    func statusLine() {
        #expect(DraftsModel.statusLine(isDirty: false, words: 1204, sources: 3).hasPrefix("Saved · "))
        #expect(DraftsModel.statusLine(isDirty: false, words: 1204, sources: 3).hasSuffix(" words · 3 sources"))
        #expect(DraftsModel.statusLine(isDirty: true, words: 1, sources: 0) == "Unsaved changes · 1 word")
    }

    @Test("Words are counted as words, not spaces")
    func wordCount() {
        #expect(DraftsModel.wordCount("  Two words.\n\n> A quote — here ") == 5)
        #expect(DraftsModel.wordCount("") == 0)
    }
}

@Suite("Dropped quotes join Sources")
struct DroppedQuoteCitationTests {
    @Test("A cited quote gives its article's URL and the quoted text")
    func citation() throws {
        let markdown = "> First line.\n> Second line.\n\n— [example.com](https://www.example.com/a?b=1)\n"
        let citation = try #require(QuotePrefill.citation(in: markdown))
        #expect(citation.url == "https://www.example.com/a?b=1")
        #expect(citation.excerpt == "First line.\nSecond line.")
    }

    @Test("An attribution without a web link gives nothing")
    func noLink() {
        #expect(QuotePrefill.citation(in: "> Words.\n\n— Example") == nil)
        #expect(QuotePrefill.citation(in: "Not a quote") == nil)
    }
}

@Suite("Pane minimums")
struct PaneMinimumTests {
    @Test("The window is wide enough for every pane it shows")
    func windowWidth() {
        #expect(MainView.PaneMinimum.windowWidth(sidebar: true, draftPanel: true) == 982)
        #expect(MainView.PaneMinimum.windowWidth(sidebar: false, draftPanel: true) == 801)
        #expect(MainView.PaneMinimum.windowWidth(sidebar: false, draftPanel: false) == 720)
    }
}

// Type themes (DPUI): the pairing behind "From the Typefaces Theme".
@Suite struct TypeThemeTests {
    @Test func themeFacesResolve() {
        #expect(BundledFont.registerAll())
        #expect(TypeTheme.frontPage.textNSFont(size: 14).familyName == "Newsreader")
        #expect(TypeTheme.frontPage.headlineNSFont(size: 21).familyName == "Libre Franklin")
        #expect(TypeTheme.bulletin.headlineNSFont(size: 21).familyName == "Schibsted Grotesk")
        #expect(TypeTheme.metro.textNSFont(size: 14).familyName == "Avenir")
        #expect(TypeTheme.wire.textNSFont(size: 14).familyName == "Charter")
    }

    @Test func draftHeadingsTakeTheHeadlineFace() {
        BundledFont.registerAll()
        let body = AppTypeface.theme.nsFont(size: 14, theme: .frontPage)
        let heading = AppTypeface.theme.nsFont(size: 21, weight: .semibold, theme: .frontPage)
        #expect(body.familyName == "Newsreader")
        #expect(heading.familyName == "Libre Franklin")
    }

    @Test func savedTypefaceCarriesOver() {
        #expect(AppearanceDefaults.typeface(stored: nil, hasTypeTheme: false) == .theme)
        #expect(AppearanceDefaults.typeface(stored: "system", hasTypeTheme: false) == .theme)
        #expect(AppearanceDefaults.typeface(stored: "system", hasTypeTheme: true) == .system)
        #expect(AppearanceDefaults.typeface(stored: "charter", hasTypeTheme: false) == .charter)
    }
}

// Reading faces bundled in DPUI (BLUESKY.md item 14).
@Suite struct ReadingFaceTests {
    @Test func bundledFacesResolveToTheirFamily() {
        #expect(BundledFont.registerAll())
        for face in [AppTypeface.ebGaramond, .courierPrime] {
            #expect(face.nsFont(size: 14).familyName == face.fontFamily)
        }
        #expect(AppTypeface(rawValue: "courierPrime") == .courierPrime)
    }

    @Test func boldDraftHeadingsStayInTheFace() {
        BundledFont.registerAll()
        let heading = AppTypeface.courierPrime.nsFont(size: 21, weight: .semibold)
        #expect(heading.familyName == "Courier Prime")
        #expect(NSFontManager.shared.traits(of: heading).contains(.boldFontMask))
    }
}
