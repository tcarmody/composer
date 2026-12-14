/**
 * Spelling and grammar for a draft, run in the browser with no model or backend call.
 *
 * These are Composer's own checks for the marks a bad splice leaves: a doubled word, a doubled
 * or missing space, a space before punctuation, doubled punctuation. They mirror the Mac app's
 * Proofreader (app/Composer/Composer/Models/Proofreader.swift), rule for rule.
 *
 * Spelling is checked against a Hunspell English dictionary (`spelling`, with the dictionary
 * loaded on first use by `loadSpeller`), where the Mac app uses macOS's checker. Where it reports
 * the same stretch as one of Composer's own checks, Composer's is kept.
 *
 * The web editor holds Markdown, not rendered text, so nothing inside a link address, a bare
 * URL, an autolink or code is checked: those are addresses and code, not copy.
 */

export type ProofKind = 'spelling' | 'doubledWord' | 'spacing' | 'punctuation'

export const PROOF_KIND_LABELS: Record<ProofKind, string> = {
  spelling: 'Spelling',
  doubledWord: 'Doubled word',
  spacing: 'Spacing',
  punctuation: 'Punctuation',
}

export interface ProofIssue {
  kind: ProofKind
  /** Where it is in the text (UTF-16 offsets, as a textarea's selection counts them) */
  start: number
  end: number
  /** The text at [start, end) when it was found, so a stale position can be noticed */
  found: string
  message: string
  /** What to put in place of `found`, when there is one clear repair */
  suggestion: string | null
}

export function proofKey(issue: ProofIssue): string {
  return `${issue.kind}:${issue.found}`
}

interface Rule {
  kind: ProofKind
  pattern: RegExp
  message: string
  repair: (m: RegExpExecArray) => string | null
}

/** Doubled words that are good English */
const FINE_DOUBLED = new Set(['that', 'had', 'is', 'do', 'very', 'bye', 'no', 'ha'])

// JavaScript's \b and \w know only ASCII, so word edges are spelled out to cover any letter.
const W = String.raw`[\p{L}\p{N}_]`

const RULES: Rule[] = [
  {
    kind: 'doubledWord',
    pattern: new RegExp(
      String.raw`(?<!${W})((?:${W}+[ \t]+){0,2}${W}+)[ \t]+\1(?!${W})`,
      'giu'
    ),
    message: 'The same words twice in a row.',
    repair: (m) => (FINE_DOUBLED.has(m[1].toLowerCase()) ? null : m[1]),
  },
  {
    kind: 'spacing',
    pattern: /(?<=\S) {2,}(?=\S)/gu,
    message: 'More than one space between words.',
    repair: () => ' ',
  },
  {
    kind: 'spacing',
    pattern: /(?<=[\p{L}\p{N})\]”’"']) +([,.;:!?])(?![\p{L}\p{N}])/gu,
    message: 'A space before punctuation.',
    repair: (m) => m[1],
  },
  {
    kind: 'spacing',
    pattern: /(?<=\p{Ll}\p{Ll})([,;:])(?=\p{L})|(?<=\p{Ll}\p{Ll})([.!?])(?=\p{Lu}\p{Ll})/gu,
    message: 'No space after punctuation.',
    repair: (m) => m[0] + ' ',
  },
  {
    kind: 'punctuation',
    pattern: /(?<!\.)\.\.(?!\.)|([,;:])\1+|[,;:]\.|\.[,;:]|[,;]([!?])/gu,
    message: 'Doubled punctuation.',
    repair: (m) => {
      const found = m[0]
      // Keep the stronger mark: a full stop over a comma, a question mark over a comma.
      const strong = [...found].reverse().find((c) => '.!?'.includes(c))
      return strong ?? found[0]
    },
  },
]

/** Stretches of Markdown that aren't copy: code, link addresses, autolinks and bare URLs. */
const NOT_COPY: RegExp[] = [
  /^(```|~~~)[^\n]*\n[\s\S]*?(?:^\1[^\n]*$|(?![\s\S]))/gm, // fenced code, to its fence or the end
  /`[^`\n]+`/g, // inline code
  /\]\([^)\s]*(?:\([^)\s]*\)[^)\s]*)*\)/g, // a link's address, from "](" to ")"
  /<[a-z][a-z0-9+.-]*:[^>\s]*>/gi, // an autolink
  /\b(?:https?:\/\/|www\.)[^\s<>()]+/gi, // a bare URL
]

function notCopy(text: string): Array<[number, number]> {
  const out: Array<[number, number]> = []
  for (const re of NOT_COPY) {
    re.lastIndex = 0
    for (const m of text.matchAll(re)) out.push([m.index, m.index + m[0].length])
  }
  return out
}

export function mechanical(text: string): ProofIssue[] {
  const skip = notCopy(text)
  const inSkipped = (s: number, e: number) => skip.some(([a, b]) => s < b && a < e)
  const out: ProofIssue[] = []
  for (const rule of RULES) {
    rule.pattern.lastIndex = 0
    let m: RegExpExecArray | null
    while ((m = rule.pattern.exec(text)) !== null) {
      if (m[0].length === 0) {
        rule.pattern.lastIndex++
        continue
      }
      const start = m.index
      const end = start + m[0].length
      const suggestion = rule.repair(m)
      // A doubled word that is good English ("had had") is not reported.
      if (rule.kind === 'doubledWord' && suggestion === null) continue
      if (inSkipped(start, end)) continue
      out.push({ kind: rule.kind, start, end, found: m[0], message: rule.message, suggestion })
    }
  }
  // A doubled word wins over the spacing inside it.
  return out
    .filter(
      (issue) =>
        issue.kind === 'doubledWord' ||
        !out.some((d) => d.kind === 'doubledWord' && d.start <= issue.start && issue.end <= d.end)
    )
    .sort((a, b) => a.start - b.start)
}

// -- spelling -----------------------------------------------------------------------------

export interface Speller {
  correct(word: string): boolean
  suggest(word: string): string[]
}

let speller: Promise<Speller> | null = null

/** The English dictionary, fetched and parsed once, on first use (it is about half a megabyte). */
export function loadSpeller(): Promise<Speller> {
  speller ??= Promise.all([
    import('nspell'),
    import('../../node_modules/dictionary-en/index.aff?raw'),
    import('../../node_modules/dictionary-en/index.dic?raw'),
  ]).then(([nspell, aff, dic]) => nspell.default(aff.default, dic.default))
  speller.catch(() => {
    speller = null
  })
  return speller
}

const IGNORED_KEY = 'composer.proof.ignoredWords'

/** Words the writer has told the checker to leave alone, kept in this browser. */
export function ignoredWords(): Set<string> {
  try {
    return new Set(JSON.parse(localStorage.getItem(IGNORED_KEY) ?? '[]') as string[])
  } catch {
    return new Set()
  }
}

export function ignoreWord(word: string): void {
  const words = ignoredWords()
  words.add(word.toLowerCase())
  try {
    localStorage.setItem(IGNORED_KEY, JSON.stringify([...words]))
  } catch {
    // Storage full or blocked: the word is ignored for this panel only
  }
}

// A word: letters, with apostrophes or hyphens inside it.
const WORD = /[\p{L}]+(?:['’][\p{L}]+)*/gu
/** Suggestions are slow to compute, so only this many misspellings get them. */
const MAX_SUGGESTED = 40

/** Words not in the dictionary. Names and acronyms written with a capital inside the word
 * (OpenAI, GPT), words with digits, and words in link addresses, URLs and code are skipped. */
export function spelling(text: string, dict: Speller, ignored: Set<string> = new Set()): ProofIssue[] {
  const skip = notCopy(text)
  const out: ProofIssue[] = []
  const known = new Map<string, boolean>()
  for (const m of text.matchAll(WORD)) {
    const raw = m[0]
    const start = m.index
    const end = start + raw.length
    // Part of a longer token with digits or underscores ("GPT4o", "snake_case")
    if (/[\p{N}_]/u.test(text[start - 1] ?? '') || /[\p{N}_]/u.test(text[end] ?? '')) continue
    if (raw.length < 2 || /\p{Lu}/u.test(raw.slice(1))) continue
    if (ignored.has(raw.toLowerCase())) continue
    if (skip.some(([a, b]) => start < b && a < end)) continue
    const word = raw.replace(/’/g, "'")
    let ok = known.get(word)
    if (ok === undefined) {
      ok = dict.correct(word) || dict.correct(word.replace(/'s$/, ''))
      known.set(word, ok)
    }
    if (ok) continue
    let suggestion: string | null = null
    let message = 'Not in the dictionary.'
    if (out.length < MAX_SUGGESTED) {
      const guesses = dict.suggest(word)
      if (guesses.length) {
        suggestion = raw.includes('’') ? guesses[0].replace(/'/g, '’') : guesses[0]
        message = `Not in the dictionary. Did you mean ${guesses.slice(0, 3).join(', ')}?`
      }
    }
    out.push({ kind: 'spelling', start, end, found: raw, message, suggestion })
  }
  return out
}

/** Everything found: Composer's own checks, and spelling when the dictionary is loaded. */
export function proofread(text: string, dict?: Speller | null, ignored?: Set<string>): ProofIssue[] {
  const own = mechanical(text)
  if (!dict) return own
  const others = spelling(text, dict, ignored).filter(
    (s) => !own.some((o) => s.start < o.end && o.start < s.end)
  )
  return [...own, ...others].sort((a, b) => a.start - b.start)
}
