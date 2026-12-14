import Foundation
import Testing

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
}
