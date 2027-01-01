import { useEffect, useRef, useState } from 'react'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import {
  deleteDraft,
  getDraft,
  patchDraft,
  PUBLICATIONS,
  type Draft,
  type DraftStatus,
  type Publication,
} from '../lib/api'
import { useReadOnly } from '../lib/readOnly'
import { cn } from '../lib/utils'
import { FactCheckPanel } from './FactCheckPanel'
import { ReadyPanel } from './ReadyPanel'
import { HistoryPanel } from './HistoryPanel'
import { StylePanel } from './StylePanel'
import { curlTypedQuotes } from '../lib/smartQuotes'

interface Props {
  draftId: string | null
  onDeleted: () => void
  focusRequest?: number
  onOpenItem?: (itemId: string) => void
}

const AUTOSAVE_DELAY_MS = 1200

export function DraftEditor({ draftId, onDeleted, focusRequest, onOpenItem }: Props) {
  const qc = useQueryClient()
  const readOnly = useReadOnly('draft')

  const { data, isLoading, isError, error } = useQuery({
    queryKey: ['draft', draftId],
    queryFn: () => getDraft(draftId!),
    enabled: Boolean(draftId),
  })

  const [title, setTitle] = useState('')
  const [body, setBody] = useState('')
  const [status, setStatus] = useState<DraftStatus>('wip')
  const [savedAt, setSavedAt] = useState<Date | null>(null)
  const loadedRef = useRef<{
    id: string
    title: string
    body: string
    status: DraftStatus
  } | null>(null)
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const textareaRef = useRef<HTMLTextAreaElement>(null)
  const lastFocusHandledRef = useRef<number | undefined>(undefined)
  const [contextMenu, setContextMenu] = useState<{
    x: number
    y: number
    selection: string | null
  } | null>(null)
  const [factCheck, setFactCheck] = useState<{ selection: string | null } | null>(
    null
  )
  // The style check: `checkedBody` is the saved Markdown it read, and `run`
  // remounts the panel for a fresh check.
  const [style, setStyle] = useState<{
    run: number
    plan: string
    fresh: boolean
    checkedBody: string
  } | null>(null)
  const [styleSaving, setStyleSaving] = useState(false)
  const [showHistory, setShowHistory] = useState(false)
  const [showReady, setShowReady] = useState(false)

  useEffect(() => {
    if (!contextMenu) return
    const close = () => setContextMenu(null)
    window.addEventListener('mousedown', close)
    window.addEventListener('keydown', close)
    window.addEventListener('blur', close)
    return () => {
      window.removeEventListener('mousedown', close)
      window.removeEventListener('keydown', close)
      window.removeEventListener('blur', close)
    }
  }, [contextMenu])

  const openContextMenu = (e: React.MouseEvent<HTMLTextAreaElement>) => {
    e.preventDefault()
    const ta = textareaRef.current
    if (!ta) return
    const start = ta.selectionStart
    const end = ta.selectionEnd
    const sel = end > start ? body.slice(start, end).trim() : null
    setContextMenu({ x: e.clientX, y: e.clientY, selection: sel || null })
  }

  const startFactCheck = (selection: string | null) => {
    setContextMenu(null)
    setFactCheck({ selection })
  }

  // The check reads the saved draft, so unsaved edits are saved first.
  // `fresh` starts over; otherwise the backend resumes the draft's last check if the draft
  // hasn't changed since, with the decisions made on it.
  const startStyleCheck = async (plan = '', fresh = false) => {
    setContextMenu(null)
    const loaded = loadedRef.current
    const dirty =
      !!loaded &&
      (title !== loaded.title || body !== loaded.body || status !== loaded.status)
    const checked = body
    if (dirty) {
      if (timerRef.current) clearTimeout(timerRef.current)
      setStyleSaving(true)
      try {
        await patchMutation.mutateAsync({ title: title || null, body: checked, status })
      } catch {
        setStyleSaving(false)
        return
      }
      setStyleSaving(false)
    }
    setStyle((prev) => ({ run: (prev?.run ?? 0) + 1, plan, fresh, checkedBody: checked }))
  }

  // The backend has written the style check's changes: show what it saved.
  const onStyleApplied = (updated: Draft) => {
    loadedRef.current = {
      id: updated.id,
      title: updated.title ?? '',
      body: updated.body,
      status: updated.status,
    }
    setBody(updated.body)
    setSavedAt(new Date())
    qc.setQueryData(['draft', updated.id], updated)
    qc.invalidateQueries({ queryKey: ['drafts'] })
  }

  // Save edits not yet saved, before a restore replaces the draft. False if the save failed.
  const flushUnsaved = async (): Promise<boolean> => {
    const loaded = loadedRef.current
    const dirty =
      !!loaded &&
      (title !== loaded.title || body !== loaded.body || status !== loaded.status)
    if (!dirty) return true
    if (timerRef.current) clearTimeout(timerRef.current)
    try {
      await patchMutation.mutateAsync({ title: title || null, body, status })
      return true
    } catch {
      return false
    }
  }

  // A new publication changes which style checks the draft gets. Unsaved edits are saved
  // first, so the draft that comes back is the one on screen; a check made for the old
  // publication is closed.
  const [publicationSaving, setPublicationSaving] = useState(false)
  const changePublication = async (publication: Publication) => {
    setPublicationSaving(true)
    try {
      if (!(await flushUnsaved())) return
      const updated = await patchDraft(draftId!, { publication })
      setStyle(null)
      qc.setQueryData(['draft', updated.id], updated)
      qc.invalidateQueries({ queryKey: ['drafts'] })
      qc.invalidateQueries({ queryKey: ['readiness', updated.id] })
    } finally {
      setPublicationSaving(false)
    }
  }

  // An earlier version is back: show it, title and all, with nothing left to save.
  const onRestored = (updated: Draft) => {
    loadedRef.current = {
      id: updated.id,
      title: updated.title ?? '',
      body: updated.body,
      status: updated.status,
    }
    setTitle(updated.title ?? '')
    setBody(updated.body)
    setStatus(updated.status)
    setSavedAt(new Date())
    qc.setQueryData(['draft', updated.id], updated)
    qc.invalidateQueries({ queryKey: ['drafts'] })
  }

  const locateInDraft = (offset: number, length: number) => {
    const ta = textareaRef.current
    if (!ta) return
    ta.focus()
    ta.setSelectionRange(offset, offset + length)
    // Scroll the selection into view by approximating its line.
    const before = body.slice(0, offset)
    const line = before.split('\n').length - 1
    const lineHeight = 20
    ta.scrollTop = Math.max(0, line * lineHeight - ta.clientHeight / 2)
  }

  // A proofreading fix: put `text` in place of [start, end), unless the draft has moved on
  // and no longer reads `expected` there.
  const replaceInDraft = (start: number, end: number, text: string, expected: string) => {
    if (readOnly || body.slice(start, end) !== expected) return
    setBody(body.slice(0, start) + text + body.slice(end))
    const ta = textareaRef.current
    if (ta) {
      const at = start + text.length
      requestAnimationFrame(() => {
        ta.focus()
        ta.setSelectionRange(at, at)
      })
    }
  }

  useEffect(() => {
    if (!data) {
      loadedRef.current = null
      setTitle('')
      setBody('')
      setStatus('wip')
      setSavedAt(null)
      return
    }
    loadedRef.current = {
      id: data.id,
      title: data.title ?? '',
      body: data.body,
      status: data.status,
    }
    setTitle(data.title ?? '')
    setBody(data.body)
    setStatus(data.status)
    setSavedAt(null)
  }, [data])

  const patchMutation = useMutation({
    mutationFn: (payload: {
      title: string | null
      body: string
      status: DraftStatus
    }) => patchDraft(draftId!, payload),
    onSuccess: (updated) => {
      loadedRef.current = {
        id: updated.id,
        title: updated.title ?? '',
        body: updated.body,
        status: updated.status,
      }
      setSavedAt(new Date())
      qc.setQueryData(['draft', updated.id], updated)
      qc.invalidateQueries({ queryKey: ['drafts'] })
    },
  })

  const deleteMutation = useMutation({
    mutationFn: () => deleteDraft(draftId!),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['drafts'] })
      qc.removeQueries({ queryKey: ['draft', draftId] })
      onDeleted()
    },
  })

  useEffect(() => {
    if (!draftId || !loadedRef.current || loadedRef.current.id !== draftId)
      return
    const loaded = loadedRef.current
    const isDirty =
      title !== loaded.title ||
      body !== loaded.body ||
      status !== loaded.status
    if (!isDirty) return

    if (timerRef.current) clearTimeout(timerRef.current)
    timerRef.current = setTimeout(() => {
      patchMutation.mutate({ title: title || null, body, status })
    }, AUTOSAVE_DELAY_MS)

    return () => {
      if (timerRef.current) clearTimeout(timerRef.current)
    }
  }, [title, body, status, draftId, patchMutation])

  useEffect(() => {
    return () => {
      if (timerRef.current) clearTimeout(timerRef.current)
    }
  }, [])

  useEffect(() => {
    if (focusRequest === undefined) return
    if (lastFocusHandledRef.current === focusRequest) return
    if (!data || data.id !== draftId) return
    const el = textareaRef.current
    if (!el) return
    lastFocusHandledRef.current = focusRequest
    el.focus()
    const end = el.value.length
    el.setSelectionRange(end, end)
  }, [focusRequest, data, draftId])

  if (!draftId) {
    return (
      <div className="p-8 text-sm text-muted-foreground">
        {readOnly ? 'Select a draft.' : 'Select a draft, or start a new one.'}
      </div>
    )
  }
  if (isLoading) {
    return <div className="p-8 text-sm text-muted-foreground">Loading…</div>
  }
  if (isError) {
    return (
      <div className="p-8 text-sm text-red-600">
        Failed to load: {(error as Error).message}
      </div>
    )
  }
  if (!data) return null

  const loaded = loadedRef.current
  const isDirty =
    !!loaded &&
    (title !== loaded.title ||
      body !== loaded.body ||
      status !== loaded.status)

  return (
    <div className="flex h-full w-full">
      <div className="flex flex-col h-full flex-1 max-w-3xl w-full mx-auto">
        <header className="p-6 pb-3 border-b space-y-3">
          <div className="flex items-start justify-between gap-4">
            <input
              value={title}
              onChange={(e) => setTitle(e.target.value)}
              readOnly={readOnly}
              placeholder="Untitled draft"
              className="flex-1 text-2xl font-semibold leading-tight bg-transparent focus:outline-none placeholder:text-muted-foreground/50"
            />
            <div className="flex items-center gap-2 shrink-0">
              <SaveStatus
                isDirty={isDirty}
                isSaving={patchMutation.isPending}
                savedAt={savedAt}
                hasError={patchMutation.isError}
              />
            </div>
          </div>
          <div className="flex items-center gap-2 flex-wrap">
            <StatusPicker value={status} onChange={setStatus} disabled={readOnly} />
            <PublicationPicker
              value={data.publication ?? null}
              onChange={changePublication}
              disabled={readOnly || publicationSaving}
            />
            <div className="flex-1" />
            <button
              onClick={() => setShowReady((v) => !v)}
              className="text-xs border px-3 py-1 rounded-md hover:bg-muted"
              title="Everything still open before publishing, in one list"
            >
              Ready?
            </button>
            <button
              onClick={() => startFactCheck(null)}
              disabled={Boolean(factCheck)}
              className="text-xs border px-3 py-1 rounded-md hover:bg-muted disabled:opacity-50"
              title="Fact-check the entire draft"
            >
              Fact-check
            </button>
            <button
              onClick={() => startStyleCheck(style?.plan ?? '')}
              disabled={styleSaving}
              className="text-xs border px-3 py-1 rounded-md hover:bg-muted disabled:opacity-50"
              title="Check the draft against its publication's style guide"
            >
              {styleSaving ? 'Saving…' : 'Style'}
            </button>
            <button
              onClick={() => setShowHistory((v) => !v)}
              className="text-xs border px-3 py-1 rounded-md hover:bg-muted"
              title="Browse and restore earlier versions of this draft"
            >
              History
            </button>
            <ExportMenu draft={data} currentBody={body} currentTitle={title} />
            {!readOnly && (
              <button
                onClick={() => {
                  if (confirm('Delete this draft?')) deleteMutation.mutate()
                }}
                disabled={deleteMutation.isPending}
                className="text-xs border px-3 py-1 rounded-md hover:bg-muted text-red-600 disabled:opacity-50"
              >
                Delete
              </button>
            )}
          </div>
        </header>
        <textarea
          ref={textareaRef}
          value={body}
          onChange={(e) => setBody(e.target.value)}
          onKeyDown={curlTypedQuotes}
          readOnly={readOnly}
          onContextMenu={openContextMenu}
          spellCheck
          placeholder="Start writing in markdown…"
          className="flex-1 w-full p-6 text-sm font-mono leading-relaxed bg-transparent resize-none focus:outline-none"
        />
        {contextMenu && (
          <ContextMenu
            x={contextMenu.x}
            y={contextMenu.y}
            selection={contextMenu.selection}
            onFactCheckSelection={() =>
              startFactCheck(contextMenu.selection)
            }
            onFactCheckDraft={() => startFactCheck(null)}
            onStyleCheck={() => startStyleCheck(style?.plan ?? '')}
          />
        )}
      </div>
      {factCheck && (
        <FactCheckPanel
          draftId={data.id}
          selection={factCheck.selection}
          onClose={() => setFactCheck(null)}
          onLocate={locateInDraft}
          onOpenItem={onOpenItem}
        />
      )}
      {showReady && (
        <ReadyPanel
          draftId={data.id}
          body={body}
          savedVersion={data.updated_at}
          beforeCheck={flushUnsaved}
          onClose={() => setShowReady(false)}
          onLocate={locateInDraft}
        />
      )}
      {showHistory && (
        <HistoryPanel
          draftId={data.id}
          draftUpdatedAt={data.updated_at}
          onClose={() => setShowHistory(false)}
          beforeRestore={flushUnsaved}
          onRestored={onRestored}
        />
      )}
      {style && (
        <StylePanel
          key={style.run}
          draftId={data.id}
          plan={style.plan}
          fresh={style.fresh}
          checkedBody={style.checkedBody}
          currentBody={body}
          onClose={() => setStyle(null)}
          onLocate={locateInDraft}
          onReplace={replaceInDraft}
          onApplied={onStyleApplied}
          onRecheck={(plan) => startStyleCheck(plan, true)}
        />
      )}
    </div>
  )
}

function ContextMenu({
  x,
  y,
  selection,
  onFactCheckSelection,
  onFactCheckDraft,
  onStyleCheck,
}: {
  x: number
  y: number
  selection: string | null
  onFactCheckSelection: () => void
  onFactCheckDraft: () => void
  onStyleCheck: () => void
}) {
  return (
    <div
      style={{ left: x, top: y }}
      className="fixed z-50 w-56 rounded-md border bg-background shadow-md text-sm py-1"
      onMouseDown={(e) => e.stopPropagation()}
    >
      {selection && (
        <button
          className="w-full text-left px-3 py-1.5 hover:bg-muted"
          onMouseDown={(e) => {
            e.stopPropagation()
            onFactCheckSelection()
          }}
        >
          Fact-check selection
        </button>
      )}
      <button
        className="w-full text-left px-3 py-1.5 hover:bg-muted"
        onMouseDown={(e) => {
          e.stopPropagation()
          onFactCheckDraft()
        }}
      >
        Fact-check entire draft
      </button>
      <button
        className="w-full text-left px-3 py-1.5 hover:bg-muted"
        onMouseDown={(e) => {
          e.stopPropagation()
          onStyleCheck()
        }}
      >
        Check style
      </button>
    </div>
  )
}

function StatusPicker({
  value,
  onChange,
  disabled = false,
}: {
  value: DraftStatus
  onChange: (s: DraftStatus) => void
  disabled?: boolean
}) {
  return (
    <div className="inline-flex rounded-md border text-xs overflow-hidden">
      {(['wip', 'final'] as DraftStatus[]).map((s) => (
        <button
          key={s}
          onClick={() => onChange(s)}
          disabled={disabled}
          className={cn(
            'px-3 py-1 transition-colors',
            value === s
              ? 'bg-foreground text-background'
              : 'bg-background hover:bg-muted disabled:hover:bg-background disabled:text-muted-foreground'
          )}
        >
          {s === 'wip' ? 'Draft' : 'Final'}
        </button>
      ))}
    </div>
  )
}

function PublicationPicker({
  value,
  onChange,
  disabled = false,
}: {
  value: Publication | null
  onChange: (p: Publication) => void
  disabled?: boolean
}) {
  return (
    <select
      value={value ?? ''}
      onChange={(e) => onChange(e.target.value as Publication)}
      disabled={disabled}
      aria-label="Publication"
      title="The publication this draft is for, which chooses its style checks"
      className={cn(
        'text-xs border rounded-md px-2 py-1 bg-background',
        !value && 'text-muted-foreground'
      )}
    >
      {!value && (
        <option value="" disabled>
          Publication…
        </option>
      )}
      {PUBLICATIONS.map((p) => (
        <option key={p.id} value={p.id}>
          {p.name}
        </option>
      ))}
    </select>
  )
}

function SaveStatus({
  isDirty,
  isSaving,
  savedAt,
  hasError,
}: {
  isDirty: boolean
  isSaving: boolean
  savedAt: Date | null
  hasError: boolean
}) {
  if (hasError) {
    return <span className="text-xs text-red-600">save failed</span>
  }
  if (isSaving) {
    return <span className="text-xs text-muted-foreground">Saving…</span>
  }
  if (isDirty) {
    return <span className="text-xs text-muted-foreground">Unsaved</span>
  }
  if (savedAt) {
    return <span className="text-xs text-muted-foreground">Saved</span>
  }
  return null
}

function safeFilename(title: string, ext: string): string {
  const base = title.trim() || 'Untitled'
  const safe = base
    .replace(/[^A-Za-z0-9 _-]/g, '')
    .trim()
    .replace(/\s+/g, '-')
  return `${safe || 'Untitled'}.${ext}`
}

function buildMarkdown(title: string, body: string): string {
  const trimmed = title.trim()
  if (trimmed && !body.startsWith('# ')) {
    return `# ${trimmed}\n\n${body}`
  }
  return body
}

function download(filename: string, contents: string, mime: string) {
  const blob = new Blob([contents], { type: `${mime};charset=utf-8` })
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  a.download = filename
  document.body.appendChild(a)
  a.click()
  document.body.removeChild(a)
  URL.revokeObjectURL(url)
}

function ExportMenu({
  draft,
  currentBody,
  currentTitle,
}: {
  draft: Draft
  currentBody: string
  currentTitle: string
}) {
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (!open) return
    const onClick = (e: MouseEvent) => {
      if (!ref.current?.contains(e.target as Node)) setOpen(false)
    }
    const onEsc = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setOpen(false)
    }
    window.addEventListener('mousedown', onClick)
    window.addEventListener('keydown', onEsc)
    return () => {
      window.removeEventListener('mousedown', onClick)
      window.removeEventListener('keydown', onEsc)
    }
  }, [open])

  const effectiveTitle = currentTitle || draft.title || ''
  const markdown = buildMarkdown(effectiveTitle, currentBody)

  const copyMarkdown = async () => {
    await navigator.clipboard.writeText(markdown)
    setOpen(false)
  }

  const downloadMarkdown = () => {
    download(
      safeFilename(effectiveTitle, 'md'),
      markdown,
      'text/markdown'
    )
    setOpen(false)
  }

  return (
    <div ref={ref} className="relative">
      <button
        onClick={() => setOpen((v) => !v)}
        className="text-xs border px-3 py-1 rounded-md hover:bg-muted"
      >
        Export ▾
      </button>
      {open && (
        <div className="absolute right-0 top-full mt-1 z-10 w-56 rounded-md border bg-background shadow-md text-sm py-1">
          <button
            onClick={copyMarkdown}
            className="w-full text-left px-3 py-1.5 hover:bg-muted"
          >
            Copy as Markdown
          </button>
          <button
            onClick={downloadMarkdown}
            className="w-full text-left px-3 py-1.5 hover:bg-muted"
          >
            Download .md
          </button>
        </div>
      )}
    </div>
  )
}
