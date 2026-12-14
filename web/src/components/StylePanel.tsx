import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  applyStyleCheck,
  decideStyleFlag,
  errorDetail,
  getStyleCheck,
  getStylePlans,
  revertStyleFix,
  rewriteStyleSections,
  streamStyleCheck,
  type Draft,
  type StyleCheck,
  type StyleFix,
  type StyleFlag,
  type StyleFlagAction,
  type StylePlans,
  type StyleReading,
} from '../lib/api'
import {
  ignoredWords,
  ignoreWord,
  loadSpeller,
  PROOF_KIND_LABELS,
  proofKey,
  proofread,
  type ProofIssue,
  type Speller,
} from '../lib/proofread'
import { useReadOnly } from '../lib/readOnly'
import { cn } from '../lib/utils'

/**
 * The style check beside the draft: The Batch style checker's fixes and flags,
 * decided one by one, then applied to the draft in one step.
 *
 * The check reads the saved draft, so the editor saves before showing this, and
 * passes the Markdown it saved as `checkedBody`. An edit since then makes the
 * check stale: its positions no longer fit, so it can't be applied until it is
 * run again. Checking again goes back through the editor (`onRecheck`), which
 * saves first and shows a fresh panel.
 */
interface Props {
  draftId: string
  plan: string
  /** Start over even if the draft hasn't changed (Check again); otherwise resume its last check */
  fresh: boolean
  checkedBody: string
  currentBody: string
  onClose: () => void
  onLocate: (offset: number, length: number) => void
  /** Replace [start, end) of the editor's text, if it still reads `expected` there */
  onReplace: (start: number, end: number, text: string, expected: string) => void
  onApplied: (draft: Draft) => void
  onRecheck: (plan: string) => void
}

export function StylePanel({
  draftId,
  plan,
  fresh,
  checkedBody,
  currentBody,
  onClose,
  onLocate,
  onReplace,
  onApplied,
  onRecheck,
}: Props) {
  const readOnly = useReadOnly('draft')
  const [check, setCheck] = useState<StyleCheck | null>(null)
  const [plans, setPlans] = useState<StylePlans | null>(null)
  const [phase, setPhase] = useState<'starting' | 'ready' | 'error'>('starting')
  const [topError, setTopError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [notApplied, setNotApplied] = useState<
    { was: string; now: string }[]
  >([])
  const followRef = useRef<number | null>(null)

  useEffect(() => {
    getStylePlans().then(setPlans).catch(() => setPlans(null))
  }, [])

  // Ask after the check while background work (a section rewrite) is still out.
  const follow = useCallback(() => {
    if (followRef.current) window.clearTimeout(followRef.current)
    followRef.current = window.setTimeout(async () => {
      try {
        const fresh = await getStyleCheck(draftId)
        setCheck(fresh)
        if (fresh.reading.state === 'running' || fresh.rewriting.state === 'running') {
          follow()
        }
      } catch {
        follow()
      }
    }, 1500)
  }, [draftId])

  useEffect(() => {
    return () => {
      if (followRef.current) window.clearTimeout(followRef.current)
    }
  }, [])

  useEffect(() => {
    const controller = new AbortController()
    let cancelled = false
    setCheck(null)
    setPhase('starting')
    setTopError(null)
    setNotice(null)
    setNotApplied([])
    const go = async () => {
      try {
        for await (const ev of streamStyleCheck({
          draftId,
          plan: plan || null,
          fresh,
          signal: controller.signal,
        })) {
          if (cancelled) break
          if (ev.type === 'progress') {
            setCheck((prev) =>
              prev
                ? { ...prev, reading: ev.reading, rewriting: ev.rewriting, version: ev.version }
                : prev
            )
          } else {
            setCheck(ev.check)
            setPhase('ready')
          }
        }
      } catch (e) {
        if (cancelled || (e as Error).name === 'AbortError') return
        setTopError(errorDetail(e))
        setPhase('error')
      }
    }
    go()
    return () => {
      cancelled = true
      controller.abort()
    }
  }, [draftId, plan, fresh])

  const stale = currentBody !== checkedBody || Boolean(check?.stale)

  const request = async (work: () => Promise<StyleCheck>) => {
    if (busy) return
    setBusy(true)
    setNotice(null)
    try {
      setCheck(await work())
    } catch (e) {
      setNotice(errorDetail(e))
    } finally {
      setBusy(false)
    }
  }

  const decide = (flag: StyleFlag, action: StyleFlagAction, text?: string) =>
    request(() => decideStyleFlag(draftId, flag.id, action, text ? { text } : {}))

  const toggleFix = (fix: StyleFix) =>
    request(() => revertStyleFix(draftId, fix.id, !fix.reverted))

  const rewrite = async () => {
    await request(() => rewriteStyleSections(draftId))
    follow()
  }

  const apply = async () => {
    if (stale) {
      setNotice('The draft has changed since it was checked. Check again.')
      return
    }
    setBusy(true)
    setNotice(null)
    try {
      const result = await applyStyleCheck(draftId)
      onApplied(result.draft)
      setNotApplied(result.not_applied)
      setCheck(await getStyleCheck(draftId))
      setNotice(
        result.not_applied.length
          ? 'Applied, except the changes listed below: make those by hand.'
          : 'Applied. The draft now holds the accepted changes.'
      )
    } catch (e) {
      setNotice(errorDetail(e))
    } finally {
      setBusy(false)
    }
  }

  const checkAgain = (nextPlan?: string) => onRecheck(nextPlan ?? plan)

  const locate = (id: string) => {
    const span = check?.markdown_spans[id]
    if (span && !stale) onLocate(span[0], span[1] - span[0])
  }

  const working =
    check?.reading.state === 'running' || check?.rewriting.state === 'running'
  const activeFixes = check?.fixes.filter((f) => !f.reverted).length ?? 0
  const taken = check?.flags.filter((f) => f.status === 'approved' || f.status === 'edited').length ?? 0
  const open = check?.flags.filter((f) => f.status === 'open').length ?? 0
  const toApply = activeFixes + taken
  const defects = check?.verification?.discrepancies.filter((d) => d.severity === 'defect') ?? []

  const status =
    phase === 'starting'
      ? 'Reading the draft…'
      : phase === 'error'
        ? 'Style check failed'
        : check?.applied
          ? 'Applied to the draft'
          : check?.reading.state === 'running'
            ? progressLabel(check.reading)
            : check?.rewriting.state === 'running'
              ? 'Rewriting the sections…'
              : `${open} open of ${check?.flags.length ?? 0} · ${activeFixes} fixes`

  return (
    <aside className="w-96 shrink-0 border-l flex flex-col h-full bg-background">
      <header className="px-4 py-3 border-b flex items-center justify-between gap-2">
        <div className="min-w-0">
          <div className="text-sm font-semibold">Style</div>
          <div className="text-xs text-muted-foreground truncate">{status}</div>
        </div>
        <div className="flex items-center gap-1">
          <select
            value={plan}
            onChange={(e) => checkAgain(e.target.value)}
            className="text-xs border rounded-md px-1 py-1 max-w-36 bg-background"
            title="Which models read the draft"
            aria-label="Which models read the draft"
          >
            <option value="">
              Default{plans ? ` (${plans.plans.find((p) => p.id === plans.default)?.label ?? plans.default})` : ''}
            </option>
            {plans?.plans.map((p) => (
              <option key={p.id} value={p.id} disabled={!p.available} title={p.why_not || p.label}>
                {p.label}
                {p.available ? '' : ' — not set up'}
              </option>
            ))}
          </select>
          <button
            onClick={() => checkAgain()}
            className="text-xs border px-2 py-1 rounded-md hover:bg-muted"
            title="Check again"
            aria-label="Check again"
          >
            ↻
          </button>
          <button
            onClick={onClose}
            className="text-xs border px-2 py-1 rounded-md hover:bg-muted"
            aria-label="Close style panel"
          >
            ✕
          </button>
        </div>
      </header>

      <div className="flex-1 overflow-y-auto p-3 space-y-2">
        {topError && <Banner tone="bad">{topError}</Banner>}
        {notice && (
          <Banner tone={notice.startsWith('Applied') ? 'good' : 'warn'}>{notice}</Banner>
        )}
        {stale && check && !check.applied && (
          <Banner tone="warn">
            The draft has changed since it was checked, so these changes can't be
            applied. Check again.
          </Banner>
        )}
        {plans?.guide.bundled && (
          <Banner tone="info">Using the bundled example guide, not The Batch's own.</Banner>
        )}
        {defects.length > 0 && (
          <Banner tone="bad">
            Stop: the safety check found a number, name, quotation or link that
            changed. Don't apply. {defects.map((d) => `${d.kind}: ${d.detail}`).join(' ')}
          </Banner>
        )}
        {check?.notes.map((n) => (
          <Banner key={n} tone="warn">
            {n}
          </Banner>
        ))}
        {check &&
          Object.entries(check.pass_errors).map(([label, err]) => (
            <Banner key={label} tone="bad">
              {label} did not run: {err}
            </Banner>
          ))}

        <ProofBlock body={currentBody} readOnly={readOnly} onLocate={onLocate} onReplace={onReplace} />

        {phase === 'starting' && !check && (
          <div className="text-xs text-muted-foreground p-3">Reading the draft…</div>
        )}

        {check && (
          <>
            <div className="text-xs text-muted-foreground">
              Read as a {check.genre.genre === 'research summary' ? 'research summary' : 'news story'}
              {check.plan ? ` with ${check.plan.label}` : ''}.
              {check.reading.state === 'running' && <> {waiting(check.reading)}</>}
            </div>

            {check.genre.genre === 'research summary' && (
              <RewriteBlock
                check={check}
                disabled={busy || check.applied || check.reading.state === 'running'}
                onRewrite={rewrite}
              />
            )}

            <details open className="text-sm">
              <summary className="font-medium cursor-pointer py-1">
                Fixes made without asking ({check.fixes.length})
              </summary>
              <div className="space-y-1 pt-1">
                {check.fixes.length === 0 && (
                  <div className="text-xs text-muted-foreground">None.</div>
                )}
                {check.fixes.map((fix) => (
                  <FixRow
                    key={fix.id}
                    fix={fix}
                    disabled={busy || check.applied}
                    onToggle={() => toggleFix(fix)}
                    onLocate={() => locate(fix.id)}
                  />
                ))}
              </div>
            </details>

            <div className="text-sm font-medium pt-1">Flags ({check.flags.length})</div>
            {check.flags.length === 0 && (
              <div className="text-xs text-muted-foreground">
                {check.reading.state === 'running' ? 'None yet.' : 'Nothing to decide.'}
              </div>
            )}
            {check.flags.map((flag, i) => (
              <FlagCard
                key={flag.id}
                number={i + 1}
                flag={flag}
                disabled={busy || check.applied}
                canRegenerate={check.reading.state !== 'running'}
                onDecide={(action, text) => decide(flag, action, text)}
                onLocate={() => locate(flag.id)}
              />
            ))}

            {notApplied.length > 0 && (
              <div className="space-y-1 pt-2">
                <div className="text-sm font-medium">Make these by hand</div>
                <div className="text-xs text-muted-foreground">
                  They would have cut a bold, italic or code run in two, so they weren't written.
                </div>
                {notApplied.map((n, i) => (
                  <div key={i} className="text-xs">
                    <div className="line-through text-red-700">{n.was}</div>
                    <div className="text-green-700">{n.now || '(cut)'}</div>
                  </div>
                ))}
              </div>
            )}
          </>
        )}
      </div>

      {check && (
        <footer className="px-4 py-2 border-t flex items-center gap-2">
          <span className="text-xs text-muted-foreground flex-1">
            {toApply === 0 ? 'Nothing to apply' : `${toApply} change${toApply === 1 ? '' : 's'} to apply`}
          </span>
          {readOnly ? (
            <span className="text-xs text-muted-foreground">Apply on your Mac</span>
          ) : (
            <button
              onClick={apply}
              disabled={busy || stale || check.applied || working || toApply === 0}
              className="text-xs px-3 py-1 rounded-md bg-foreground text-background disabled:opacity-40"
              title="Write the fixes and the accepted flags into the draft"
            >
              Apply to draft
            </button>
          )}
        </footer>
      )}
    </aside>
  )
}

function progressLabel(reading: StyleReading): string {
  const all = reading.done.length + reading.pending.length
  return all === 0 ? 'Reading the draft…' : `${reading.done.length} of ${all} checks back`
}

function waiting(reading: StyleReading): string {
  if (reading.phase === 'finishing') {
    return 'All the checks are back; writing repairs for the flags that need one.'
  }
  const pending = reading.pending.map((p) => p.replace(/^Pass \w+ — /, ''))
  return pending.length
    ? `Still waiting on ${pending.join(', ')}. Their flags arrive together.`
    : 'Starting the reading passes.'
}

function Banner({
  tone,
  children,
}: {
  tone: 'bad' | 'warn' | 'good' | 'info'
  children: React.ReactNode
}) {
  return (
    <div
      className={cn(
        'text-xs rounded-md p-3 border',
        tone === 'bad' && 'text-red-700 border-red-200 bg-red-50',
        tone === 'warn' && 'text-amber-800 border-amber-200 bg-amber-50',
        tone === 'good' && 'text-green-800 border-green-200 bg-green-50',
        tone === 'info' && 'text-muted-foreground border-border'
      )}
    >
      {children}
    </div>
  )
}

function RewriteBlock({
  check,
  disabled,
  onRewrite,
}: {
  check: StyleCheck
  disabled: boolean
  onRewrite: () => void
}) {
  const rw = check.rewriting
  if (rw.state === 'running') {
    return (
      <div className="text-xs text-muted-foreground border rounded-md p-3">
        Rewriting the sections to accord with each other…
      </div>
    )
  }
  return (
    <div className="text-xs border rounded-md p-3 space-y-1">
      {rw.state === 'done' && (
        <div>
          {rw.sections === 0
            ? 'No section needed rewriting.'
            : `${rw.sections} section${rw.sections === 1 ? '' : 's'} rewritten; each is a flag below.`}
        </div>
      )}
      {rw.accord_after.map((d, i) => (
        <div key={i} className="text-muted-foreground">
          Still out of accord: {d.section} — {d.problem}
        </div>
      ))}
      <button
        onClick={onRewrite}
        disabled={disabled}
        className="border px-2 py-1 rounded-md hover:bg-muted disabled:opacity-50"
        title="Rewrite each section, read the article whole, and rewrite again the sections out of accord with the rest"
      >
        {rw.state === 'idle' ? 'Rewrite the sections' : 'Rewrite them again'}
      </button>
    </div>
  )
}

/**
 * Spelling and grammar: Composer's own checks for the marks a bad splice leaves, run on the
 * editor's text as it stands (see lib/proofread). Fixing one edits the draft, which, like any
 * edit, puts the style check out of date.
 */
function ProofBlock({
  body,
  readOnly,
  onLocate,
  onReplace,
}: {
  body: string
  readOnly: boolean
  onLocate: (offset: number, length: number) => void
  onReplace: (start: number, end: number, text: string, expected: string) => void
}) {
  const [ignored, setIgnored] = useState<Set<string>>(() => new Set())
  const [words, setWords] = useState<Set<string>>(ignoredWords)
  const [dict, setDict] = useState<Speller | null>(null)
  const [dictError, setDictError] = useState(false)
  useEffect(() => {
    let live = true
    loadSpeller().then(
      (d) => live && setDict(d),
      () => live && setDictError(true)
    )
    return () => {
      live = false
    }
  }, [])
  // Spelling suggestions take a moment on a long draft, so wait for typing to pause.
  const [settled, setSettled] = useState(body)
  useEffect(() => {
    const t = setTimeout(() => setSettled(body), 400)
    return () => clearTimeout(t)
  }, [body])
  const issues = useMemo(
    () => proofread(settled, dict, words).filter((i) => !ignored.has(proofKey(i))),
    [settled, dict, words, ignored]
  )
  // A spelling is ignored everywhere, in every draft; anything else only here.
  const ignore = (issue: ProofIssue) => {
    if (issue.kind === 'spelling') {
      ignoreWord(issue.found)
      setWords(ignoredWords())
    } else {
      setIgnored((prev) => new Set(prev).add(proofKey(issue)))
    }
  }

  return (
    <details open className="text-sm">
      <summary className="font-medium cursor-pointer py-1">
        Spelling and grammar ({issues.length})
      </summary>
      <div className="space-y-1 pt-1">
        <div className="text-xs text-muted-foreground">
          {dictError
            ? "Typos, doubled words, stray spaces and doubled punctuation. The dictionary didn't load, so spelling isn't checked."
            : dict
              ? 'Typos, doubled words, stray spaces and doubled punctuation.'
              : 'Doubled words, stray spaces and doubled punctuation. Loading the dictionary…'}
        </div>
        {issues.length === 0 && <div className="text-xs text-muted-foreground">Nothing found.</div>}
        {issues.map((issue) => (
          <ProofRow
            key={`${issue.kind}:${issue.start}:${issue.end}`}
            issue={issue}
            context={contextOf(settled, issue)}
            readOnly={readOnly}
            onShow={() => onLocate(issue.start, issue.end - issue.start)}
            onFix={() => onReplace(issue.start, issue.end, issue.suggestion ?? '', issue.found)}
            onIgnore={() => ignore(issue)}
          />
        ))}
      </div>
    </details>
  )
}

/** A few words either side of an issue, so a lone comma or space can be read in place. */
function contextOf(body: string, issue: ProofIssue): [string, string] {
  const line = (s: string) => s.split('\n')
  const before = line(body.slice(Math.max(0, issue.start - 24), issue.start)).pop() ?? ''
  const after = line(body.slice(issue.end, issue.end + 24))[0] ?? ''
  const trimBefore = before.length >= 24 ? '…' + before.replace(/^\S*\s/, '') : before
  const trimAfter = after.length >= 24 ? after.replace(/\s\S*$/, '') + '…' : after
  return [trimBefore, trimAfter]
}

/** Spaces made visible, so "two spaces" reads as something. */
const visible = (s: string) => s.replace(/ /g, '\u2423')

function ProofRow({
  issue,
  context,
  readOnly,
  onShow,
  onFix,
  onIgnore,
}: {
  issue: ProofIssue
  context: [string, string]
  readOnly: boolean
  onShow: () => void
  onFix: () => void
  onIgnore: () => void
}) {
  return (
    <div className="flex items-start gap-2 text-xs">
      <button onClick={onShow} className="flex-1 text-left hover:underline" title="Find in the draft">
        <span className="text-muted-foreground">{context[0]}</span>
        <span className="line-through text-red-700 whitespace-pre-wrap">{visible(issue.found)}</span>
        {issue.suggestion !== null && (
          <span className="text-green-700 whitespace-pre-wrap">{visible(issue.suggestion)}</span>
        )}
        <span className="text-muted-foreground">{context[1]}</span>
        <div className="text-muted-foreground">
          {PROOF_KIND_LABELS[issue.kind]}. {issue.message}
        </div>
      </button>
      {!readOnly && issue.suggestion !== null && (
        <button onClick={onFix} className="border px-2 py-0.5 rounded-md hover:bg-muted shrink-0">
          Fix
        </button>
      )}
      <button onClick={onIgnore} className="border px-2 py-0.5 rounded-md hover:bg-muted shrink-0">
        Ignore
      </button>
    </div>
  )
}

function FixRow({
  fix,
  disabled,
  onToggle,
  onLocate,
}: {
  fix: StyleFix
  disabled: boolean
  onToggle: () => void
  onLocate: () => void
}) {
  return (
    <div className="flex items-start gap-2 text-xs">
      <button
        onClick={onLocate}
        className={cn('flex-1 text-left hover:underline', fix.reverted && 'opacity-50')}
        title="Find in the draft"
      >
        <span className="line-through text-red-700">{fix.before}</span>
        {' → '}
        <span className="text-green-700">{fix.after}</span>
        <div className="text-muted-foreground no-underline">{fix.why}</div>
      </button>
      <button
        onClick={onToggle}
        disabled={disabled}
        className="border px-2 py-0.5 rounded-md hover:bg-muted disabled:opacity-50 shrink-0"
      >
        {fix.reverted ? 'Restore' : 'Undo'}
      </button>
    </div>
  )
}

function FlagCard({
  number,
  flag,
  disabled,
  canRegenerate,
  onDecide,
  onLocate,
}: {
  number: number
  flag: StyleFlag
  disabled: boolean
  canRegenerate: boolean
  onDecide: (action: StyleFlagAction, text?: string) => void
  onLocate: () => void
}) {
  const [editing, setEditing] = useState(false)
  const [text, setText] = useState('')
  const isOpen = flag.status === 'open'
  const taken = flag.status === 'approved' || flag.status === 'edited'
  const hasSuggestion = Boolean(flag.proposal) || flag.deletion
  const wording = flag.status === 'edited' && flag.resolution != null ? flag.resolution : flag.proposal
  const rewrite = flag.pass.startsWith('Rewrite')

  return (
    <article
      className={cn(
        'border rounded-md p-3 text-sm space-y-2',
        taken ? 'border-green-200' : hasSuggestion && isOpen ? 'border-amber-200' : 'border-border',
        !isOpen && 'opacity-75'
      )}
    >
      <div className="flex items-start gap-2">
        <span className="text-xs font-semibold tabular-nums mt-0.5">{number}</span>
        <button
          onClick={onLocate}
          disabled={!flag.anchored}
          className="flex-1 text-left leading-snug enabled:hover:underline"
          title={flag.anchored ? 'Find in the draft' : 'Could not locate in the draft'}
        >
          {flag.location && (
            <div className="text-[11px] font-semibold text-muted-foreground">{flag.location}</div>
          )}
          {flag.why}
        </button>
      </div>

      {rewrite ? (
        <div className="text-xs text-green-700 whitespace-pre-wrap line-clamp-6">{wording}</div>
      ) : flag.deletion && flag.status !== 'edited' ? (
        <div className="text-xs">
          <div className="line-through text-red-700">{flag.passage}</div>
          <div className="text-muted-foreground">Cut this.</div>
        </div>
      ) : hasSuggestion || flag.status === 'edited' ? (
        <div className="text-xs space-y-0.5">
          <div className="line-through text-red-700">{flag.passage}</div>
          <div className="text-green-700">{wording}</div>
        </div>
      ) : (
        <div className="text-xs text-muted-foreground">“{flag.passage}”</div>
      )}

      {flag.note && <div className="text-[11px] text-muted-foreground">{flag.note}</div>}

      {editing ? (
        <div className="space-y-1">
          <textarea
            value={text}
            onChange={(e) => setText(e.target.value)}
            rows={3}
            className="w-full text-xs border rounded-md p-2 bg-transparent"
          />
          <div className="flex gap-1">
            <button
              onClick={() => {
                onDecide('edit', text)
                setEditing(false)
              }}
              className="text-xs px-2 py-1 rounded-md bg-foreground text-background"
            >
              Use my wording
            </button>
            <button onClick={() => setEditing(false)} className="text-xs border px-2 py-1 rounded-md">
              Cancel
            </button>
          </div>
        </div>
      ) : isOpen ? (
        <div className="flex flex-wrap gap-1">
          {hasSuggestion && flag.anchored && !flag.query_only && (
            <SmallButton primary disabled={disabled} onClick={() => onDecide('approve')}>
              Accept
            </SmallButton>
          )}
          {flag.anchored && !flag.query_only && (
            <SmallButton
              disabled={disabled}
              onClick={() => {
                setText(hasSuggestion && !flag.deletion ? flag.proposal : flag.passage)
                setEditing(true)
              }}
            >
              Edit
            </SmallButton>
          )}
          <SmallButton disabled={disabled} onClick={() => onDecide('dismiss')}>
            Reject
          </SmallButton>
          {!flag.query_only && canRegenerate && !rewrite && (
            <SmallButton disabled={disabled} onClick={() => onDecide('regenerate')}>
              New suggestion
            </SmallButton>
          )}
        </div>
      ) : (
        <div className="flex items-center gap-2 text-xs text-muted-foreground">
          <span className="flex-1">
            {taken
              ? flag.status === 'edited'
                ? 'Your wording'
                : 'Accepted'
              : flag.settled_by
                ? `Made by flag ${flag.settled_by}`
                : 'Rejected'}
          </span>
          <SmallButton disabled={disabled} onClick={() => onDecide('reopen')}>
            Undo
          </SmallButton>
        </div>
      )}
    </article>
  )
}

function SmallButton({
  children,
  onClick,
  disabled,
  primary,
}: {
  children: React.ReactNode
  onClick: () => void
  disabled?: boolean
  primary?: boolean
}) {
  return (
    <button
      onClick={onClick}
      disabled={disabled}
      className={cn(
        'text-xs px-2 py-1 rounded-md disabled:opacity-50',
        primary ? 'bg-foreground text-background' : 'border hover:bg-muted'
      )}
    >
      {children}
    </button>
  )
}
