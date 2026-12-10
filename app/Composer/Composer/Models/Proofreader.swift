import AppKit
import Foundation

/// One thing the proofreader found in the draft.
struct ProofIssue: Identifiable, Equatable {
    enum Kind: String {
        case spelling, grammar, doubledWord, spacing, punctuation

        var label: String {
            switch self {
            case .spelling: return "Spelling"
            case .grammar: return "Grammar"
            case .doubledWord: return "Doubled word"
            case .spacing: return "Spacing"
            case .punctuation: return "Punctuation"
            }
        }
    }

    let kind: Kind
    /// Where it is, in the editor text's UTF-16 offsets
    let range: NSRange
    /// The text at `range` when it was found, so a stale position can be noticed
    let found: String
    let message: String
    /// What to put in place of `found`, when there is one clear repair
    let suggestion: String?

    var id: String { "\(kind.rawValue):\(range.location):\(range.length):\(found)" }
}

/// Spelling and grammar for the draft, run in the app with no model or backend call.
///
/// Two sources:
/// - **Composer's own checks** for the marks a bad splice leaves: a doubled word, a doubled or
///   missing space, a space before punctuation, doubled punctuation. These are what an accepted
///   correction used to leave behind (see CorrectionSplice), so they are checked exactly.
/// - **macOS's spelling and grammar checker** (NSSpellChecker), for typos and general grammar.
///   Where it reports the same stretch as one of Composer's own checks, Composer's is kept.
enum Proofreader {
    static func check(_ text: String, useSystem: Bool = true) -> [ProofIssue] {
        let own = mechanical(text)
        guard useSystem else { return own }
        let others = system(text).filter { issue in
            !own.contains { NSIntersectionRange($0.range, issue.range).length > 0
                || NSLocationInRange(issue.range.location, $0.range) }
        }
        return (own + others).sorted { $0.range.location < $1.range.location }
    }

    // MARK: Composer's own checks

    private struct Rule {
        let kind: ProofIssue.Kind
        let pattern: String
        let options: NSRegularExpression.Options
        let message: String
        /// The repair, given the match
        let repair: (NSTextCheckingResult, NSString) -> String?
    }

    /// Doubled words that are good English
    private static let fineDoubled: Set<String> = ["that", "had", "is", "do", "very", "bye", "no", "ha"]

    private static let rules: [Rule] = [
        Rule(kind: .doubledWord, pattern: #"\b((?:\w+[ \t]+){0,2}\w+)[ \t]+\1\b"#, options: [.caseInsensitive],
             message: "The same words twice in a row.",
             repair: { m, s in
                 let word = s.substring(with: m.range(at: 1))
                 return fineDoubled.contains(word.lowercased()) ? nil : word
             }),
        Rule(kind: .spacing, pattern: #"(?<=\S) {2,}(?=\S)"#, options: [],
             message: "More than one space between words.",
             repair: { _, _ in " " }),
        Rule(kind: .spacing, pattern: #"(?<=[\p{L}\p{N}\)\]”’\"']) +([,.;:!?])(?![\p{L}\p{N}])"#,
             options: [], message: "A space before punctuation.",
             repair: { m, s in s.substring(with: m.range(at: 1)) }),
        Rule(kind: .spacing, pattern: #"(?<=\p{Ll}\p{Ll})([,;:])(?=\p{L})|(?<=\p{Ll}\p{Ll})([.!?])(?=\p{Lu}\p{Ll})"#,
             options: [], message: "No space after punctuation.",
             repair: { m, s in s.substring(with: m.range) + " " }),
        Rule(kind: .punctuation, pattern: #"(?<!\.)\.\.(?!\.)|([,;:])\1+|[,;:]\.|\.[,;:]|[,;]([!?])"#,
             options: [], message: "Doubled punctuation.",
             repair: { m, s in
                 let found = s.substring(with: m.range)
                 // Keep the stronger mark: a full stop over a comma, a question mark over a comma.
                 if let strong = found.last(where: { ".!?".contains($0) }) { return String(strong) }
                 return String(found.prefix(1))
             }),
    ]

    static func mechanical(_ text: String) -> [ProofIssue] {
        let ns = text as NSString
        var out: [ProofIssue] = []
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: rule.options) else { continue }
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let found = ns.substring(with: m.range)
                let repair = rule.repair(m, ns)
                // A doubled word that is good English ("had had") is not reported.
                if rule.kind == .doubledWord && repair == nil { continue }
                out.append(ProofIssue(kind: rule.kind, range: m.range, found: found,
                                      message: rule.message, suggestion: repair))
            }
        }
        // A doubled word wins over the spacing inside it.
        return out.filter { issue in
            issue.kind == .doubledWord || !out.contains {
                $0.kind == .doubledWord && NSIntersectionRange($0.range, issue.range).length == issue.range.length
            }
        }.sorted { $0.range.location < $1.range.location }
    }

    // MARK: macOS's checker

    private static let documentTag = NSSpellChecker.uniqueSpellDocumentTag()

    static func system(_ text: String) -> [ProofIssue] {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        let checker = NSSpellChecker.shared
        let types = NSTextCheckingResult.CheckingType.spelling.rawValue
            | NSTextCheckingResult.CheckingType.grammar.rawValue
        let results = checker.check(text, range: NSRange(location: 0, length: ns.length),
                                    types: types, options: nil,
                                    inSpellDocumentWithTag: documentTag,
                                    orthography: nil, wordCount: nil)
        var out: [ProofIssue] = []
        for r in results {
            switch r.resultType {
            case .spelling:
                let word = ns.substring(with: r.range)
                let guesses = checker.guesses(forWordRange: r.range, in: text, language: nil,
                                              inSpellDocumentWithTag: documentTag) ?? []
                out.append(ProofIssue(kind: .spelling, range: r.range, found: word,
                                      message: guesses.isEmpty ? "Not in the dictionary."
                                          : "Not in the dictionary. Did you mean \(guesses.prefix(3).joined(separator: ", "))?",
                                      suggestion: guesses.first))
            case .grammar:
                for detail in r.grammarDetails ?? [] {
                    guard let local = (detail["NSGrammarRange"] as? NSValue)?.rangeValue else { continue }
                    // Grammar ranges are given within the sentence the result covers.
                    let range = NSRange(location: r.range.location + local.location, length: local.length)
                    guard NSMaxRange(range) <= ns.length else { continue }
                    let message = (detail["NSGrammarUserDescription"] as? String) ?? "Possible grammar problem."
                    let corrections = (detail["NSGrammarCorrections"] as? [String]) ?? []
                    out.append(ProofIssue(kind: .grammar, range: range, found: ns.substring(with: range),
                                          message: message, suggestion: corrections.first))
                }
            default:
                continue
            }
        }
        return out
    }

    /// Leave this word alone in later checks, for this run of the app.
    static func ignore(_ word: String) {
        NSSpellChecker.shared.ignoreWord(word, inSpellDocumentWithTag: documentTag)
    }
}
