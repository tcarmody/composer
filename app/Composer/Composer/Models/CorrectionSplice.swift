import Foundation

/// Putting a fact-check correction into the draft so that only the intended words change.
///
/// The fact-checker quotes a claim from the draft and writes a correction "that the writer could
/// paste in". Pasted over the quote as it stands, the correction mangles the copy at its edges:
/// it usually ends with a full stop the draft already has after the quote, opens with a capital
/// in mid-sentence, drops the space the quote ended with, or starts by repeating the words just
/// before the quote. And a quote that appears twice was looked for from the top, so the correction
/// could land on the wrong sentence.
///
/// So the correction goes in by these rules, which mirror batchstyle's `fit.py` for the style
/// checker's suggestions:
///
/// - **The right occurrence.** The quote is looked for nearest where the fact-checker said it
///   was; one quoted with straight quotes or other spacing still finds the draft's curly quotes.
/// - **Edges fit the copy.** The correction keeps the quote's leading and trailing space, does not
///   repeat words the draft has just before or after the quote, keeps or drops a sentence's full
///   stop to match, and keeps the sentence's capital (or lack of one).
/// - **Only changed words are replaced.** Words the correction shares with the quote at either
///   end are left in place, so their bold, italics and links survive.
enum CorrectionSplice {
    struct Edit: Equatable {
        /// What to replace, in the text's UTF-16 offsets (NSString / NSTextStorage)
        let range: NSRange
        let replacement: String
    }

    // MARK: Finding the quote

    /// The quote's range in the text: the exact occurrence nearest `hint`, else the nearest
    /// match that differs only in its quotation marks, dashes or spacing.
    static func locate(_ quote: String, in text: String, near hint: Int? = nil) -> NSRange? {
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ns = text as NSString
        var found: [NSRange] = []
        var from = 0
        while from < ns.length {
            let r = ns.range(of: quote, options: [], range: NSRange(location: from, length: ns.length - from))
            if r.location == NSNotFound { break }
            found.append(r)
            from = r.location + 1
        }
        if found.isEmpty, let regex = try? NSRegularExpression(pattern: loosePattern(trimmed)) {
            found = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }
        guard let hint else { return found.first }
        return found.min { abs($0.location - hint) < abs($1.location - hint) }
    }

    private static func loosePattern(_ quote: String) -> String {
        let words = quote.split(whereSeparator: \.isWhitespace).map { word -> String in
            var out = ""
            for ch in word {
                switch ch {
                case "'", "\u{2018}", "\u{2019}": out += "['\u{2018}\u{2019}]"
                case "\"", "\u{201C}", "\u{201D}": out += "[\"\u{201C}\u{201D}]"
                case "-", "\u{2013}", "\u{2014}": out += "[-\u{2013}\u{2014}]"
                default: out += NSRegularExpression.escapedPattern(for: String(ch))
                }
            }
            return out
        }
        return words.joined(separator: "\\s+")
    }

    // MARK: Writing the correction

    /// The edit that puts `correction` in place of `range`, fitted to the copy around it and
    /// narrowed to the words that change. Nil when nothing would change.
    static func edit(replacing range: NSRange, with correction: String, in text: String) -> Edit? {
        let ns = text as NSString
        let fitted = fit(correction, replacing: range, in: text) as NSString
        let was = ns.substring(with: range) as NSString
        if was.isEqual(to: fitted as String) { return nil }

        let old = tokens(was), new = tokens(fitted)
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head,
              old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let headLength = old[..<head].reduce(0) { $0 + ($1 as NSString).length }
        let tailLength = old[(old.count - tail)...].reduce(0) { $0 + ($1 as NSString).length }
        let replacement = new[head..<(new.count - tail)].joined()
        return Edit(range: NSRange(location: range.location + headLength,
                                   length: range.length - headLength - tailLength),
                    replacement: replacement)
    }

    /// Words and the runs of space between them, which together spell the text.
    private static func tokens(_ s: NSString) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\s+|\S+"#) else { return [s as String] }
        return regex.matches(in: s as String, range: NSRange(location: 0, length: s.length))
            .map { s.substring(with: $0.range) }
    }

    private static let ends: Set<Character> = [".", "!", "?"]
    /// What a correction can end on that already closes its clause, so no full stop is added.
    private static let closes: Set<Character> = [".", "!", "?", ":", ";", ",", "\u{2026}", "\"", "'",
                                                 "\u{201D}", "\u{2019}", ")", "]"]

    /// The correction with its edges made to fit the copy around `range`.
    static func fit(_ correction: String, replacing range: NSRange, in text: String) -> String {
        let ns = text as NSString
        let passage = ns.substring(with: range)
        let before = ns.substring(to: range.location)
        let after = ns.substring(from: NSMaxRange(range))
        var core = correction.trimmingCharacters(in: .whitespacesAndNewlines)
        let (pLead, pCore, pTail) = edges(passage)
        guard !core.isEmpty, !pCore.isEmpty else { return correction }

        // Words repeated from the copy just outside the quote, within its paragraph.
        let lineBefore = before.components(separatedBy: "\n").last ?? ""
        let lineAfter = after.components(separatedBy: "\n").first ?? ""
        let own = words(pCore)
        if lineBefore.isEmpty || lineBefore.last!.isWhitespace || !pLead.isEmpty {
            let k = repeated(words(core), own, words(lineBefore), leading: true)
            if k > 0 { core = drop(k, from: core, atEnd: false) }
        }
        if lineAfter.isEmpty || lineAfter.first!.isWhitespace || !pTail.isEmpty, words(core).count > 1 {
            let k = repeated(words(core), own, words(lineAfter), leading: false)
            if k > 0 { core = drop(k, from: core, atEnd: true) }
        }
        guard !core.isEmpty else { return correction }

        // Sentence ends.
        let next = after.first
        // The copy goes on with the same sentence after the quote: a comma, or a lower-case word.
        let goesOn = lineAfter.drop(while: { $0 == " " || $0 == "\t" }).first
            .map { !$0.isUppercase && !ends.contains($0) && $0 != "\"" && $0 != "\u{201C}" } ?? false
        if let last = core.last, ends.contains(last), pCore.last != last, pTail.isEmpty,
           next == last || goesOn {
            core = String(core.dropLast()).trimmingCharacters(in: .whitespaces)
        } else if let pLast = pCore.last, ends.contains(pLast), let last = core.last,
                  !closes.contains(last), next == nil || next!.isWhitespace {
            core.append(pLast)
        }

        // A sentence's capital, or the lack of one in mid-sentence.
        if let p = pCore.first, let c = core.first {
            let opens = opensSentence(before)
            if p.isUppercase, c.isLowercase, opens {
                core = c.uppercased() + core.dropFirst()
            } else if p.isLowercase, c.isUppercase, !opens,
                      words(core).first?.lowercased() == own.first?.lowercased() {
                core = c.lowercased() + core.dropFirst()
            }
        }
        return pLead + core + pTail
    }

    private static func edges(_ s: String) -> (String, String, String) {
        let core = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return (s, "", "") }
        let lead = String(s.prefix(while: \.isWhitespace))
        let tail = String(s.reversed().prefix(while: \.isWhitespace).reversed())
        return (lead, core, tail)
    }

    private static func words(_ s: String) -> [String] {
        s.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func repeated(_ words: [String], _ own: [String], _ beside: [String], leading: Bool) -> Int {
        var best = 0
        guard words.count > 1 else { return 0 }
        for k in 1..<words.count where k <= beside.count {
            let edge = leading ? Array(words.prefix(k)) : Array(words.suffix(k))
            let there = leading ? Array(beside.suffix(k)) : Array(beside.prefix(k))
            let mine = leading ? Array(own.prefix(k)) : Array(own.suffix(k))
            let lower = { (a: [String]) in a.map { $0.lowercased() } }
            if lower(edge) == lower(there), lower(edge) != lower(mine) { best = k }
        }
        return best
    }

    private static func drop(_ count: Int, from s: String, atEnd: Bool) -> String {
        var parts = s.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        // Remove `count` non-empty words from the chosen end, with the space beside them.
        var removed = 0
        while removed < count, !parts.isEmpty {
            let word = atEnd ? parts.removeLast() : parts.removeFirst()
            if !word.isEmpty { removed += 1 }
        }
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func opensSentence(_ before: String) -> Bool {
        let trimmed = before.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
        guard let last = trimmed.last else { return true }
        return last == "\n" || ends.contains(last)
    }
}
