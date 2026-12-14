import Foundation

enum QuoteKind {
    case note
    case draft
    case appendToDraft
}

struct QuoteSource {
    let title: String?
    let author: String?
    let url: String?
    let publishedAt: String?
    let itemId: String?

    /// The same source without its library item, for a quote whose item isn't here yet.
    var withoutItem: QuoteSource {
        QuoteSource(title: title, author: author, url: url, publishedAt: publishedAt, itemId: nil)
    }
}

/// A `composer://quote?text=…&url=…&title=…&author=…&item=…` link: a passage selected in
/// DataPoints (Article > Quote to Draft), to be appended to the current draft with its
/// citation. `item` is the Composer item id DataPoints got back when it sent the article.
struct QuoteLink {
    /// Longer selections are cut here; a link is not the place for a whole article.
    static let maxLength = 20_000

    let text: String
    let source: QuoteSource

    init?(url: URL) {
        guard url.scheme == "composer", url.host() == "quote",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        func value(_ name: String) -> String? {
            guard let raw = items.first(where: { $0.name == name })?.value else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let text = value("text") else { return nil }
        self.text = String(text.prefix(Self.maxLength))
        source = QuoteSource(
            title: value("title"),
            author: value("author"),
            url: value("url").flatMap(Self.webLink),
            publishedAt: nil,
            itemId: value("item")
        )
    }

    /// Only http and https links are cited: the link comes from outside the app.
    private static func webLink(_ string: String) -> String? {
        guard let scheme = URL(string: string)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return string
    }
}

enum QuotePrefill {
    static func build(selection: String, source: QuoteSource, smartQuotes: Bool = false) -> String {
        let quoteText = smartQuotes ? SmartQuotes.convert(selection) : selection
        let quote = quoteText
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }
            .joined(separator: "\n")
        return "\(quote)\n\n\(attribution(for: source, smartQuotes: smartQuotes))\n\n"
    }

    /// Whether `text` is a quote in the shape `build` writes: `>` lines, then an
    /// attribution line that starts with an em dash.
    static func isCitedQuote(_ text: String) -> Bool {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count >= 2, let first = lines.first, let last = lines.last else { return false }
        return first.hasPrefix(">") && last.hasPrefix("— ")
            && lines.dropLast().allSatisfy { $0.hasPrefix(">") }
    }

    /// The cited article's URL and the quoted text, from a cited quote's Markdown, for
    /// adding a dropped quote to the draft's Sources. Nil when the attribution has no
    /// web link.
    static func citation(in text: String) -> (url: String, excerpt: String)? {
        guard isCitedQuote(text) else { return nil }
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: true)
        guard let last = lines.last,
              let open = last.range(of: "]("), last.hasSuffix(")") else { return nil }
        let url = String(last[open.upperBound..<last.index(before: last.endIndex)])
        guard let scheme = URL(string: url)?.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        let excerpt = lines.dropLast()
            .map { line in
                var quoted = line.dropFirst()
                if quoted.first == " " { quoted = quoted.dropFirst() }
                return String(quoted)
            }
            .joined(separator: "\n")
        return (url, excerpt)
    }

    static func attribution(for source: QuoteSource, smartQuotes: Bool = false) -> String {
        let url = source.url?.trimmingCharacters(in: .whitespaces) ?? ""
        let outlet = outletName(forURL: url) ?? fallbackLabel(for: source, smartQuotes: smartQuotes)
        if url.isEmpty {
            return "— \(outlet)"
        }
        return "— [\(outlet)](\(url))"
    }

    /// Best-effort outlet/publisher label derived from the URL host.
    /// Strips common subdomain prefixes (`www.`, `m.`, `amp.`).
    static func outletName(forURL urlString: String) -> String? {
        guard !urlString.isEmpty,
              let url = URL(string: urlString),
              let host = url.host, !host.isEmpty else { return nil }
        var cleaned = host
        for prefix in ["www.", "m.", "amp."] {
            if cleaned.hasPrefix(prefix) {
                cleaned.removeFirst(prefix.count)
                break
            }
        }
        return cleaned
    }

    private static func fallbackLabel(for source: QuoteSource, smartQuotes: Bool) -> String {
        let title = (source.title ?? "").trimmingCharacters(in: .whitespaces)
        if title.isEmpty { return "Source" }
        return smartQuotes ? SmartQuotes.convert(title) : title
    }
}

extension Item {
    var quoteSource: QuoteSource {
        QuoteSource(title: title, author: author, url: url, publishedAt: publishedAt, itemId: id)
    }
}
