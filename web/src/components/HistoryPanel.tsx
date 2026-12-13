import { useEffect, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import {
  getDraftRevision,
  listDraftRevisions,
  restoreDraftRevision,
  type Draft,
  type DraftChangeOrigin,
} from '../lib/api'
import { useReadOnly } from '../lib/readOnly'

// A revision is the draft as it was just before a change, so each row says what replaced it.
const REPLACED_BY: Record<DraftChangeOrigin, string> = {
  edit: 'Replaced by your edits',
  style: 'Replaced by style changes',
  factcheck: 'Replaced by a fact-check correction',
  assist: 'Replaced by an AI Assist suggestion',
  append: 'Replaced when text was added',
  restore: 'Replaced by a restore',
  sync: 'Replaced by a sync',
}

// SQLite's datetime('now') is UTC with no zone marker; read it as UTC, not local time.
function formatWhen(raw: string): string {
  const iso = raw.includes('T') ? raw : raw.replace(' ', 'T')
  const d = new Date(/[zZ]|[+-]\d\d:?\d\d$/.test(iso) ? iso : `${iso}Z`)
  if (Number.isNaN(d.getTime())) return raw
  return d.toLocaleString(undefined, {
    month: 'short',
    day: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
  })
}

interface HistoryPanelProps {
  draftId: string
  // Changes when the draft is saved, so newly kept versions show up
  draftUpdatedAt: string
  onClose: () => void
  // Saves unsaved edits, so the version a restore replaces is the one on screen
  beforeRestore: () => Promise<boolean>
  onRestored: (draft: Draft) => void
}

// The draft's earlier versions, newest first. The chosen version shows here, beside the
// editor's current text; Restore puts it back and keeps the current text as a version too.
export function HistoryPanel({
  draftId,
  draftUpdatedAt,
  onClose,
  beforeRestore,
  onRestored,
}: HistoryPanelProps) {
  const readOnly = useReadOnly('draft')
  const [selectedId, setSelectedId] = useState<number | null>(null)
  const [restoring, setRestoring] = useState(false)
  const [restoreError, setRestoreError] = useState<string | null>(null)

  const list = useQuery({
    queryKey: ['draft-revisions', draftId, draftUpdatedAt],
    queryFn: () => listDraftRevisions(draftId),
  })
  const revisions = list.data?.revisions

  useEffect(() => {
    if (selectedId === null && revisions && revisions.length > 0) {
      setSelectedId(revisions[0].id)
    }
  }, [revisions, selectedId])

  const selected = useQuery({
    queryKey: ['draft-revision', draftId, selectedId],
    queryFn: () => getDraftRevision(draftId, selectedId!),
    enabled: selectedId !== null,
  })

  const restore = async () => {
    if (selectedId === null) return
    if (!confirm('Restore this version? The current text is kept as a version too.')) return
    setRestoring(true)
    setRestoreError(null)
    try {
      if (!(await beforeRestore())) {
        setRestoreError('Unsaved changes could not be saved, so nothing was restored.')
        return
      }
      const restored = await restoreDraftRevision(draftId, selectedId)
      setSelectedId(null)
      onRestored(restored)
    } catch (e) {
      setRestoreError((e as Error).message)
    } finally {
      setRestoring(false)
    }
  }

  return (
    <aside className="w-[28rem] shrink-0 border-l flex flex-col h-full bg-background">
      <header className="px-4 py-3 border-b flex items-center justify-between gap-2">
        <div className="min-w-0">
          <div className="text-sm font-semibold">History</div>
          <div className="text-xs text-muted-foreground truncate">
            Earlier versions, newest first
          </div>
        </div>
        <button
          onClick={onClose}
          className="text-xs border px-2 py-1 rounded-md hover:bg-muted"
          aria-label="Close history panel"
        >
          ✕
        </button>
      </header>

      <div className="max-h-56 overflow-y-auto border-b">
        {list.isLoading && (
          <div className="text-xs text-muted-foreground p-4">Loading…</div>
        )}
        {list.isError && (
          <div className="text-xs text-red-600 p-4">{(list.error as Error).message}</div>
        )}
        {revisions && revisions.length === 0 && (
          <div className="text-xs text-muted-foreground p-4">
            No earlier versions yet. Versions are kept as the draft changes.
          </div>
        )}
        <ul>
          {revisions?.map((r) => (
            <li key={r.id}>
              <button
                onClick={() => setSelectedId(r.id)}
                aria-current={r.id === selectedId}
                className={`w-full text-left px-4 py-2 text-xs hover:bg-muted ${
                  r.id === selectedId ? 'bg-muted' : ''
                }`}
              >
                <div className="font-medium text-foreground">{formatWhen(r.created_at)}</div>
                <div className="text-muted-foreground">
                  {REPLACED_BY[r.origin] ?? 'Replaced'} · {r.word_count} words
                </div>
              </button>
            </li>
          ))}
        </ul>
      </div>

      <div className="flex-1 overflow-y-auto p-4">
        {selected.isLoading && (
          <div className="text-xs text-muted-foreground">Loading…</div>
        )}
        {selected.data && (
          <>
            {selected.data.title && (
              <div className="text-sm font-semibold mb-2">{selected.data.title}</div>
            )}
            <pre className="text-xs font-mono leading-relaxed whitespace-pre-wrap">
              {selected.data.body || '(empty)'}
            </pre>
          </>
        )}
      </div>

      <footer className="px-4 py-3 border-t flex items-center justify-between gap-2">
        <div className="text-xs text-red-600 min-w-0">{restoreError}</div>
        {readOnly ? (
          <span className="text-xs text-muted-foreground">Restore it in Composer on your Mac.</span>
        ) : (
          <button
            onClick={restore}
            disabled={!selected.data || restoring}
            className="text-xs border px-3 py-1 rounded-md hover:bg-muted disabled:opacity-50 shrink-0"
          >
            {restoring ? 'Restoring…' : 'Restore this version'}
          </button>
        )}
      </footer>
    </aside>
  )
}
