import { useEffect, useRef, useState } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import {
  streamFactCheck,
  type FactCheckExtractedClaim,
  type FactCheckLibraryFinding,
  type FactCheckSource,
  type FactCheckVerdict,
} from '../lib/api'
import { cn } from '../lib/utils'

interface ClaimState extends FactCheckExtractedClaim {
  status: 'pending' | 'verified' | 'failed'
  verdict?: FactCheckVerdict
  explanation?: string
  suggested_correction?: string | null
  sources?: FactCheckSource[]
  library?: FactCheckLibraryFinding | null
  error?: string
}

interface Props {
  draftId: string
  selection: string | null
  onClose: () => void
  onLocate: (offset: number, length: number) => void
  /** Opens a library item, from a library source */
  onOpenItem?: (itemId: string) => void
}

const VERDICT_LABEL: Record<FactCheckVerdict, string> = {
  supported: 'Supported',
  contradicted: 'Contradicted',
  unverified: 'Unverified',
  needs_context: 'Needs context',
}

export function FactCheckPanel({
  draftId,
  selection,
  onClose,
  onLocate,
  onOpenItem,
}: Props) {
  const qc = useQueryClient()
  const [claims, setClaims] = useState<ClaimState[] | null>(null)
  const [summary, setSummary] = useState<{ found: number; unchecked: string[] } | null>(null)
  const [phase, setPhase] = useState<'extracting' | 'verifying' | 'done' | 'error'>(
    'extracting'
  )
  const [topError, setTopError] = useState<string | null>(null)
  const abortRef = useRef<AbortController | null>(null)

  useEffect(() => {
    const controller = new AbortController()
    abortRef.current = controller
    let cancelled = false

    const run = async () => {
      try {
        for await (const ev of streamFactCheck({
          draftId,
          selection,
          signal: controller.signal,
        })) {
          if (cancelled) break
          if (ev.type === 'extracted') {
            setClaims(
              ev.claims.map((c) => ({ ...c, status: 'pending' as const }))
            )
            setPhase('verifying')
          } else if (ev.type === 'verdict') {
            setClaims((prev) =>
              prev
                ? prev.map((c) =>
                    c.id === ev.claim_id
                      ? {
                          ...c,
                          status: 'verified' as const,
                          verdict: ev.verdict,
                          explanation: ev.explanation,
                          suggested_correction: ev.suggested_correction,
                          sources: ev.sources,
                          library: ev.library,
                        }
                      : c
                  )
                : prev
            )
          } else if (ev.type === 'error') {
            if (ev.claim_id) {
              setClaims((prev) =>
                prev
                  ? prev.map((c) =>
                      c.id === ev.claim_id
                        ? { ...c, status: 'failed' as const, error: ev.message }
                        : c
                    )
                  : prev
              )
            } else {
              setTopError(ev.message)
              setPhase('error')
            }
          } else if (ev.type === 'done') {
            setSummary({ found: ev.found_in_library, unchecked: ev.unchecked })
            setPhase('done')
            // A whole-draft check is kept as the draft's last: the Ready panel shows it
            if (!selection) qc.invalidateQueries({ queryKey: ['readiness', draftId] })
          }
        }
      } catch (e) {
        if (cancelled) return
        if ((e as Error).name === 'AbortError') return
        setTopError((e as Error).message)
        setPhase('error')
      }
    }
    run()
    return () => {
      cancelled = true
      controller.abort()
    }
  }, [draftId, selection])

  const headerLabel =
    phase === 'extracting'
      ? 'Reading the passage…'
      : phase === 'verifying'
        ? `Verifying ${claims?.filter((c) => c.status === 'pending').length ?? 0} of ${claims?.length ?? 0}`
        : phase === 'error'
          ? 'Fact-check failed'
          : `Done — ${claims?.length ?? 0} claim${claims?.length === 1 ? '' : 's'}`

  return (
    <aside className="w-96 shrink-0 border-l flex flex-col h-full bg-background">
      <header className="px-4 py-3 border-b flex items-center justify-between gap-2">
        <div className="min-w-0">
          <div className="text-sm font-semibold">Fact-check</div>
          <div className="text-xs text-muted-foreground truncate">
            {selection ? 'selected passage' : 'whole draft'} · {headerLabel}
          </div>
        </div>
        <button
          onClick={onClose}
          className="text-xs border px-2 py-1 rounded-md hover:bg-muted"
          aria-label="Close fact-check panel"
        >
          ✕
        </button>
      </header>
      <div className="flex-1 overflow-y-auto p-3 space-y-2">
        {topError && (
          <div className="text-xs text-red-600 border border-red-200 rounded-md p-3">
            {topError}
          </div>
        )}
        {!claims && !topError && (
          <div className="text-xs text-muted-foreground p-3">
            Looking for verifiable claims…
          </div>
        )}
        {claims?.length === 0 && phase === 'done' && (
          <div className="text-xs text-muted-foreground p-3">
            No verifiable claims found in this passage.
          </div>
        )}
        {claims?.map((c) => (
          <ClaimCard key={c.id} claim={c} onLocate={onLocate} onOpenItem={onOpenItem} />
        ))}
        {summary && claims && claims.length > 0 && (
          <div className="text-xs text-muted-foreground px-1 pt-1">
            Your library covered {summary.found} of {claims.length} claim
            {claims.length === 1 ? '' : 's'}; every claim was also checked on the web.
          </div>
        )}
        {summary && summary.unchecked.length > 0 && (
          <div className="text-xs border rounded-md p-3 space-y-1">
            <div className="font-medium">
              {summary.unchecked.length} more claim{summary.unchecked.length === 1 ? '' : 's'} not
              checked
            </div>
            <div className="text-muted-foreground">
              A check covers the {claims?.length ?? 0} most important. Select a passage to check
              these:
            </div>
            <ul className="list-disc pl-4 space-y-0.5">
              {summary.unchecked.map((u, i) => (
                <li key={i}>“{u}”</li>
              ))}
            </ul>
          </div>
        )}
      </div>
    </aside>
  )
}

function ClaimCard({
  claim,
  onLocate,
  onOpenItem,
}: {
  claim: ClaimState
  onLocate: (offset: number, length: number) => void
  onOpenItem?: (itemId: string) => void
}) {
  const locatable =
    claim.offset !== null && claim.length !== null && claim.length !== undefined
  const verdict = claim.verdict
  const tone = verdictTone(claim.status, verdict)
  return (
    <article className={cn('border rounded-md p-3 text-sm space-y-2', tone.border)}>
      <div className="flex items-start gap-2">
        <VerdictBadge status={claim.status} verdict={verdict} />
        <button
          disabled={!locatable}
          onClick={() =>
            locatable && onLocate(claim.offset as number, claim.length as number)
          }
          className={cn(
            'flex-1 text-left leading-snug',
            locatable
              ? 'hover:underline cursor-pointer'
              : 'cursor-default text-muted-foreground'
          )}
          title={locatable ? 'Jump to claim in draft' : 'Could not locate in draft'}
        >
          “{claim.claim}”
        </button>
      </div>
      {claim.status === 'pending' && (
        <div className="text-xs text-muted-foreground">Checking your library and the web…</div>
      )}
      {claim.status === 'failed' && (
        <div className="text-xs text-red-600">
          {claim.error || 'Verification failed.'}
        </div>
      )}
      {claim.status === 'verified' && claim.explanation && (
        <p className="text-xs text-muted-foreground leading-relaxed">
          {claim.explanation}
        </p>
      )}
      {claim.status === 'verified' && claim.suggested_correction && (
        <div className="text-xs border-l-2 border-amber-400 pl-2 py-1">
          <div className="font-medium text-amber-700">Suggested correction</div>
          <div className="text-foreground">{claim.suggested_correction}</div>
        </div>
      )}
      {claim.sources && claim.sources.length > 0 && (
        <SourceList sources={claim.sources.slice(0, 4)} onOpenItem={onOpenItem} />
      )}
      {claim.library && (
        <div className="text-xs border-t pt-2 space-y-1">
          <div className="font-medium">
            In your library:{' '}
            <span className={cn('px-1 rounded', verdictPillTone(claim.library.verdict))}>
              {VERDICT_LABEL[claim.library.verdict]}
            </span>
          </div>
          {claim.library.explanation && (
            <p className="text-muted-foreground leading-relaxed">{claim.library.explanation}</p>
          )}
          {claim.library.suggested_correction && (
            <div className="border-l-2 border-amber-400 pl-2 py-0.5">
              <span className="text-amber-700">Your source has: </span>
              {claim.library.suggested_correction}
            </div>
          )}
          <SourceList sources={claim.library.sources} onOpenItem={onOpenItem} />
        </div>
      )}
    </article>
  )
}

function SourceList({
  sources,
  onOpenItem,
}: {
  sources: FactCheckSource[]
  onOpenItem?: (itemId: string) => void
}) {
  return (
    <ul className="text-xs space-y-1 pt-1">
      {sources.map((s, i) => (
        <li key={i} className="leading-snug">
          {s.kind === 'library' && s.item_id ? (
            <button
              onClick={() => onOpenItem?.(s.item_id as string)}
              disabled={!onOpenItem}
              className="text-left text-blue-600 hover:underline disabled:text-foreground disabled:no-underline"
              title="Open this item in the Library"
            >
              <span className="text-[10px] uppercase tracking-wide text-muted-foreground mr-1">
                Library
              </span>
              {s.title}
            </button>
          ) : (
            <a href={s.url} target="_blank" rel="noreferrer" className="text-blue-600 hover:underline">
              {s.title}
            </a>
          )}
          {s.snippet && (
            <div className="text-muted-foreground line-clamp-2">
              {s.kind === 'library' ? `“${s.snippet}”` : s.snippet}
            </div>
          )}
        </li>
      ))}
    </ul>
  )
}

function VerdictBadge({
  status,
  verdict,
}: {
  status: ClaimState['status']
  verdict: FactCheckVerdict | undefined
}) {
  if (status === 'pending') {
    return (
      <span className="text-base mt-0.5" aria-label="Verifying">
        ⋯
      </span>
    )
  }
  if (status === 'failed') {
    return (
      <span className="text-base mt-0.5" aria-label="Failed" title="Failed">
        ⚠︎
      </span>
    )
  }
  const map: Record<FactCheckVerdict, { label: string; symbol: string }> = {
    supported: { label: 'Supported', symbol: '✓' },
    contradicted: { label: 'Contradicted', symbol: '✗' },
    unverified: { label: 'Unverified', symbol: '?' },
    needs_context: { label: 'Needs context', symbol: '!' },
  }
  const v = verdict ? map[verdict] : map.unverified
  return (
    <span
      className={cn(
        'text-xs font-medium px-1.5 py-0.5 rounded mt-0.5 shrink-0',
        verdictPillTone(verdict)
      )}
      title={v.label}
    >
      {v.symbol}
    </span>
  )
}

function verdictTone(
  status: ClaimState['status'],
  verdict: FactCheckVerdict | undefined
): { border: string } {
  if (status === 'pending') return { border: 'border-border' }
  if (status === 'failed') return { border: 'border-red-200' }
  switch (verdict) {
    case 'supported':
      return { border: 'border-green-200' }
    case 'contradicted':
      return { border: 'border-red-300' }
    case 'needs_context':
      return { border: 'border-amber-200' }
    default:
      return { border: 'border-border' }
  }
}

function verdictPillTone(v: FactCheckVerdict | undefined): string {
  switch (v) {
    case 'supported':
      return 'bg-green-100 text-green-800'
    case 'contradicted':
      return 'bg-red-100 text-red-800'
    case 'needs_context':
      return 'bg-amber-100 text-amber-800'
    default:
      return 'bg-muted text-muted-foreground'
  }
}
