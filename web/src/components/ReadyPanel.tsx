import { useEffect, useRef, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  dismissReadinessIssue,
  errorDetail,
  getReadiness,
  streamReadiness,
  type FactCheckVerdict,
  type Readiness,
  type ReadinessIssue,
} from '../lib/api'
import { cn } from '../lib/utils'

const VERDICT: Record<FactCheckVerdict, string> = {
  supported: 'Supported',
  contradicted: 'Contradicted',
  unverified: 'Unverified',
  needs_context: 'Needs context',
}

interface Props {
  draftId: string
  /** The body as it is in the editor, to find claims that have moved */
  body: string
  /** The saved draft's updated_at: a save may put the check out of date */
  savedVersion: string
  /** Saves unsaved edits; false if that failed */
  beforeCheck: () => Promise<boolean>
  onClose: () => void
  onLocate: (offset: number, length: number) => void
}

/**
 * One list of what's still open before publishing: the last whole-draft fact-check's
 * open claims in draft order, and what wasn't checked. "Check" runs whatever is missing
 * or out of date.
 */
export function ReadyPanel({ draftId, body, savedVersion, beforeCheck, onClose, onLocate }: Props) {
  const qc = useQueryClient()
  const key = ['readiness', draftId]
  const { data, error, isLoading } = useQuery({
    queryKey: key,
    queryFn: () => getReadiness(draftId),
  })
  const [progress, setProgress] = useState<{ total: number | null; done: number } | null>(
    null
  )
  const [runError, setRunError] = useState<string | null>(null)
  const abortRef = useRef<AbortController | null>(null)
  useEffect(() => () => abortRef.current?.abort(), [])
  useEffect(() => {
    qc.invalidateQueries({ queryKey: ['readiness', draftId] })
  }, [qc, draftId, savedVersion])

  const setReadiness = (r: Readiness) => qc.setQueryData(key, r)

  const check = async () => {
    setRunError(null)
    if (!(await beforeCheck())) {
      setRunError('Couldn’t save the draft, so it wasn’t checked.')
      return
    }
    const controller = new AbortController()
    abortRef.current = controller
    setProgress({ total: null, done: 0 })
    try {
      for await (const ev of streamReadiness(draftId, controller.signal)) {
        if (ev.type === 'extracted') setProgress({ total: ev.count, done: 0 })
        else if (ev.type === 'checked')
          setProgress((p) => (p ? { ...p, done: p.done + 1 } : p))
        else if (ev.type === 'readiness') setReadiness(ev.readiness)
        else if (ev.type === 'error') setRunError(ev.message)
      }
    } catch (e) {
      if ((e as Error).name !== 'AbortError') setRunError(errorDetail(e))
    } finally {
      setProgress(null)
    }
  }

  const dismiss = async (issue: ReadinessIssue) => {
    try {
      setReadiness(await dismissReadinessIssue(draftId, issue.claim_id, !issue.dismissed))
    } catch (e) {
      setRunError(errorDetail(e))
    }
  }

  // A claim's stored place holds only while the check is current; otherwise find its text
  const locate = (issue: ReadinessIssue) => {
    const current = data?.factcheck.status === 'current'
    if (current && issue.offset !== null && issue.length !== null) {
      onLocate(issue.offset, issue.length)
      return
    }
    const at = body.indexOf(issue.text)
    if (at >= 0) onLocate(at, issue.text.length)
  }

  const fc = data?.factcheck
  const needsCheck = !fc || fc.status !== 'current'
  const open = data?.issues.filter((i) => !i.dismissed) ?? []
  const dismissed = data?.issues.filter((i) => i.dismissed) ?? []

  return (
    <aside className="w-96 shrink-0 border-l flex flex-col h-full bg-background">
      <header className="px-4 py-3 border-b flex items-center justify-between gap-2">
        <div className="min-w-0">
          <div className="text-sm font-semibold">Ready to publish?</div>
          <div className="text-xs text-muted-foreground truncate">
            {progress
              ? progress.total === null
                ? 'Reading the draft…'
                : `Checking ${progress.done} of ${progress.total} claims…`
              : data?.ready
                ? 'Ready'
                : data
                  ? `${data.open} open`
                  : ''}
          </div>
        </div>
        <div className="flex gap-2">
          <button
            onClick={check}
            disabled={Boolean(progress)}
            className="text-xs border px-2 py-1 rounded-md hover:bg-muted disabled:opacity-50"
            title={
              needsCheck
                ? 'Fact-check the draft'
                : 'Nothing has changed since the last check, so nothing is checked again'
            }
          >
            Check
          </button>
          <button
            onClick={onClose}
            className="text-xs border px-2 py-1 rounded-md hover:bg-muted"
            aria-label="Close readiness panel"
          >
            ✕
          </button>
        </div>
      </header>
      <div className="flex-1 overflow-y-auto p-3 space-y-3 text-sm">
        {isLoading && <div className="text-xs text-muted-foreground">Loading…</div>}
        {(error || runError) && (
          <div className="text-xs text-red-600 border border-red-200 rounded-md p-3">
            {runError ?? errorDetail(error)}
          </div>
        )}
        {data?.ready && !progress && (
          <div className="text-xs border border-green-200 bg-green-50 text-green-800 rounded-md p-3">
            Ready. Nothing the fact-check found is still open.
          </div>
        )}
        {open.map((issue) => (
          <IssueCard key={issue.id} issue={issue} onLocate={locate} onDismiss={dismiss} />
        ))}
        {data && data.gaps.length > 0 && (
          <section className="text-xs space-y-1">
            <div className="font-medium">Not checked</div>
            <ul className="list-disc pl-4 text-muted-foreground space-y-0.5">
              {data.gaps.map((g) => (
                <li key={g}>{g}</li>
              ))}
              <li>Spelling: see Spelling and grammar in the Style panel.</li>
            </ul>
          </section>
        )}
        {dismissed.length > 0 && (
          <details className="text-xs">
            <summary className="cursor-pointer text-muted-foreground">
              {dismissed.length} dismissed
            </summary>
            <div className="space-y-2 pt-2">
              {dismissed.map((issue) => (
                <IssueCard key={issue.id} issue={issue} onLocate={locate} onDismiss={dismiss} />
              ))}
            </div>
          </details>
        )}
      </div>
    </aside>
  )
}

function IssueCard({
  issue,
  onLocate,
  onDismiss,
}: {
  issue: ReadinessIssue
  onLocate: (issue: ReadinessIssue) => void
  onDismiss: (issue: ReadinessIssue) => void
}) {
  const label =
    issue.status === 'failed'
      ? 'Not checked'
      : issue.verdict && issue.verdict !== 'supported'
        ? VERDICT[issue.verdict]
        : 'Your library disagrees'
  return (
    <article className={cn('border rounded-md p-3 space-y-1.5', issue.dismissed && 'opacity-60')}>
      <div className="flex items-start justify-between gap-2">
        <span className="text-[10px] uppercase tracking-wide text-muted-foreground">
          Fact-check · {label}
        </span>
        <button
          onClick={() => onDismiss(issue)}
          className="text-xs text-muted-foreground hover:text-foreground"
          title={issue.dismissed ? 'Bring this back' : 'Set this aside'}
        >
          {issue.dismissed ? 'Restore' : 'Dismiss'}
        </button>
      </div>
      <button
        onClick={() => onLocate(issue)}
        className="text-left leading-snug hover:underline"
        title="Select it in the draft"
      >
        “{issue.text}”
      </button>
      {issue.reason && (
        <p className="text-xs text-muted-foreground leading-relaxed">{issue.reason}</p>
      )}
      {issue.suggested_correction && (
        <div className="text-xs border-l-2 border-amber-400 pl-2 py-0.5">
          {issue.suggested_correction}
        </div>
      )}
    </article>
  )
}
