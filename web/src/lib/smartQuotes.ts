import type { KeyboardEvent } from 'react'

const LEFT_DOUBLE = '\u201C'
const RIGHT_DOUBLE = '\u201D'
const LEFT_SINGLE = '\u2018'
const RIGHT_SINGLE = '\u2019'

const OPENERS = '([{<\u2014\u2013-' + LEFT_DOUBLE + LEFT_SINGLE

/**
 * The curly mark to set in place of a straight one as it is typed, given the
 * text before the cursor: an opening mark after a space, an opening bracket,
 * a dash, another opening mark, or at the start of a line; a closing mark or
 * apostrophe otherwise. The same rule as the Mac app's SmartQuotes.typed.
 */
export function typedQuote(mark: string, before: string): string | null {
  if (mark !== '"' && mark !== "'") return null
  const prev = before.slice(-1)
  const opening = prev === '' || /\s/.test(prev) || OPENERS.includes(prev)
  if (mark === '"') return opening ? LEFT_DOUBLE : RIGHT_DOUBLE
  return opening ? LEFT_SINGLE : RIGHT_SINGLE
}

/**
 * Whether the cursor sits where Markdown keeps text as typed: a fenced code
 * block, a `code` span, a link's address, or an HTML tag.
 */
export function inVerbatim(before: string): boolean {
  const lines = before.split('\n')
  const line = lines[lines.length - 1]
  const fences = lines.slice(0, -1).filter((l) => /^\s*(```|~~~)/.test(l)).length
  if (fences % 2 === 1 || /^\s*(```|~~~)/.test(line)) return true
  if ((line.match(/`/g) ?? []).length % 2 === 1) return true
  if (/\]\([^)\s]*$/.test(line)) return true
  if (/<[A-Za-z/][^<>]*$/.test(line)) return true
  return false
}

/**
 * A textarea's onKeyDown: a straight quotation mark or apostrophe typed into
 * prose goes in curly. Undo still works, because the mark is inserted the way
 * typing inserts it.
 */
export function curlTypedQuotes(e: KeyboardEvent<HTMLTextAreaElement>): void {
  if (e.key !== '"' && e.key !== "'") return
  if (e.ctrlKey || e.metaKey || e.altKey || e.nativeEvent?.isComposing) return
  const ta = e.currentTarget
  if (ta.readOnly || ta.disabled) return
  const before = ta.value.slice(0, ta.selectionStart)
  if (inVerbatim(before)) return
  const curly = typedQuote(e.key, before)
  if (!curly) return
  e.preventDefault()
  if (!document.execCommand('insertText', false, curly)) {
    ta.setRangeText(curly, ta.selectionStart, ta.selectionEnd, 'end')
    ta.dispatchEvent(new Event('input', { bubbles: true }))
  }
}
