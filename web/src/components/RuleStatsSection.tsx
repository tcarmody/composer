import { useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { errorDetail, getStyleRuleStats, type RuleFigures } from '../lib/api'
import { cn } from '../lib/utils'

type Span = 'all_time' | 'last_30_days'

const pct = (rate: number | null) => (rate === null ? '—' : `${Math.round(rate * 100)}%`)

/**
 * How each style rule fares with you: from the checker's dismissal record in Composer's
 * style/ folder. A rule you keep dismissing is a question about the guide, not the copy.
 */
export function RuleStatsSection() {
  const [span, setSpan] = useState<Span>('all_time')
  const { data, isLoading, error } = useQuery({
    queryKey: ['style-rule-stats'],
    queryFn: () => getStyleRuleStats(),
  })
  const rows = (data?.rules ?? [])
    .map((r) => ({ ...r, n: r[span] as RuleFigures }))
    .filter((r) => r.n.shown || r.n.decided)
    .sort(
      (a, b) =>
        (b.n.dismissal_rate ?? 0) - (a.n.dismissal_rate ?? 0) || b.n.decided - a.n.decided
    )

  return (
    <section className="space-y-3 pt-8">
      <div>
        <h3 className="font-medium">Style rules</h3>
        <p className="text-xs text-muted-foreground mt-1">
          How often each rule’s flags were shown, and what you did with them. Accepted is
          approved or edited, out of those decided. Most dismissed first.
        </p>
      </div>
      <div className="flex gap-1 text-xs">
        {(['all_time', 'last_30_days'] as Span[]).map((s) => (
          <button
            key={s}
            onClick={() => setSpan(s)}
            className={cn(
              'px-2 py-1 rounded-md border',
              span === s ? 'bg-foreground text-background' : 'hover:bg-muted'
            )}
          >
            {s === 'all_time' ? 'All time' : 'Last 30 days'}
          </button>
        ))}
      </div>
      {isLoading && <div className="text-sm text-muted-foreground">Loading…</div>}
      {error && <div className="text-sm text-red-600">{errorDetail(error)}</div>}
      {data && rows.length === 0 && (
        <div className="text-sm text-muted-foreground">
          {span === 'all_time'
            ? 'No style flags yet. Run a style check and decide its flags, and the counts start here.'
            : 'Nothing in the last 30 days.'}
        </div>
      )}
      {rows.length > 0 && (
        <table className="w-full text-xs">
          <thead className="text-muted-foreground">
            <tr className="border-b">
              <th className="text-left font-medium py-1.5">Rule</th>
              <th className="text-right font-medium">Shown</th>
              <th className="text-right font-medium">Approved</th>
              <th className="text-right font-medium">Edited</th>
              <th className="text-right font-medium">Dismissed</th>
              <th className="text-right font-medium">Accepted</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((r) => {
              const often =
                r.n.dismissed >= (data?.threshold ?? 3) && (r.n.dismissal_rate ?? 0) > 0.5
              return (
                <tr key={r.rule_id} className={cn('border-b', often && 'bg-amber-50')}>
                  <td className="py-1.5">
                    <div>{r.rule_id}</div>
                    {r.guide && <div className="text-muted-foreground">{r.guide}</div>}
                  </td>
                  <td className="text-right tabular-nums">{r.n.shown}</td>
                  <td className="text-right tabular-nums">{r.n.approved}</td>
                  <td className="text-right tabular-nums">{r.n.edited}</td>
                  <td className="text-right tabular-nums">{r.n.dismissed}</td>
                  <td className="text-right tabular-nums">{pct(r.n.acceptance_rate)}</td>
                </tr>
              )
            })}
          </tbody>
        </table>
      )}
    </section>
  )
}
