import { useCallback, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import {
  Settings as SettingsIcon,
  Library as LibraryIcon,
  Layers,
  StickyNote,
  FileText,
  MessageSquareText,
  type LucideIcon,
} from 'lucide-react'
import { getHealth } from './lib/api'
import { Library } from './components/Library'
import { Collections } from './components/Collections'
import { Notes } from './components/Notes'
import { Ask } from './components/Ask'
import { Drafts } from './components/Drafts'
import { Settings } from './components/Settings'
import type { QuoteKind } from './components/ItemDetail'
import { cn } from './lib/utils'

type View = 'library' | 'collections' | 'notes' | 'ask' | 'publish' | 'settings'

function HealthBadge() {
  const { data, isError } = useQuery({
    queryKey: ['health'],
    queryFn: getHealth,
    refetchInterval: 10_000,
  })

  if (isError) {
    return <span className="text-red-600">● backend unreachable</span>
  }
  if (!data) {
    return <span>checking…</span>
  }
  return (
    <span>
      <span className="text-green-600">●</span> {data.status} · v{data.version}
    </span>
  )
}

export default function App() {
  const [view, setView] = useState<View>('library')
  const [notesSelectedId, setNotesSelectedId] = useState<string | null>(null)
  const [draftsSelectedId, setDraftsSelectedId] = useState<string | null>(null)
  const [notesFocusNonce, setNotesFocusNonce] = useState(0)
  const [draftsFocusNonce, setDraftsFocusNonce] = useState(0)
  const [libraryOpenId, setLibraryOpenId] = useState<string | null>(null)
  const openItem = useCallback((itemId: string) => {
    setLibraryOpenId(itemId)
    setView('library')
  }, [])
  const qc = useQueryClient()

  const onQuoteCreated = useCallback(
    (kind: QuoteKind, id: string) => {
      if (kind === 'note') {
        qc.invalidateQueries({ queryKey: ['notes'] })
        setNotesSelectedId(id)
        setView('notes')
        setNotesFocusNonce((n) => n + 1)
      } else {
        qc.invalidateQueries({ queryKey: ['drafts'] })
        setDraftsSelectedId(id)
        setView('publish')
        setDraftsFocusNonce((n) => n + 1)
      }
    },
    [qc]
  )

  // The shared sidebar (datapoints-common docs/UI-LANGUAGE.md, C6): the
  // same groups as the Mac app's source list, health in the footer.
  const navGroups: { label: string; items: { view: View; label: string; icon: LucideIcon }[] }[] = [
    {
      label: 'Research',
      items: [
        { view: 'library', label: 'Library', icon: LibraryIcon },
        { view: 'collections', label: 'Collections', icon: Layers },
      ],
    },
    {
      label: 'Writing',
      items: [
        { view: 'notes', label: 'Notes', icon: StickyNote },
        { view: 'publish', label: 'Drafts', icon: FileText },
      ],
    },
    { label: 'Ask', items: [{ view: 'ask', label: 'Ask', icon: MessageSquareText }] },
  ]

  return (
    <div className="h-screen flex">
      <aside className="w-52 shrink-0 border-r bg-muted/40 flex flex-col">
        <div className="px-4 pt-4 pb-2">
          <h1 className="text-lg font-semibold tracking-tight">Composer</h1>
        </div>
        <nav aria-label="Modes" className="flex-1 overflow-y-auto px-2 pb-2">
          {navGroups.map((group) => (
            <div key={group.label} className="mt-3">
              <div className="px-2 pb-1 text-xs font-medium text-muted-foreground">{group.label}</div>
              {group.items.map(({ view: v, label, icon: Icon }) => (
                <button
                  key={v}
                  onClick={() => setView(v)}
                  aria-current={view === v ? 'page' : undefined}
                  className={cn(
                    'w-full flex items-center gap-2 rounded-md px-2 py-1.5 text-sm transition-colors',
                    view === v
                      ? 'bg-muted text-foreground font-medium'
                      : 'text-muted-foreground hover:text-foreground hover:bg-muted'
                  )}
                >
                  <Icon size={16} aria-hidden="true" />
                  {label}
                </button>
              ))}
            </div>
          ))}
        </nav>
        <div className="border-t px-3 py-2 flex items-center justify-between gap-2 text-xs text-muted-foreground">
          <HealthBadge />
          <button
            onClick={() => setView('settings')}
            className={cn(
              'p-1 rounded-md transition-colors',
              view === 'settings'
                ? 'text-foreground bg-muted'
                : 'hover:text-foreground hover:bg-muted'
            )}
            title="Settings"
            aria-label="Settings"
          >
            <SettingsIcon size={16} />
          </button>
        </div>
      </aside>
      <main className="flex-1 min-w-0 flex flex-col">
      {view === 'library' && (
        <Library
          key={libraryOpenId ?? 'library'}
          onQuoteCreated={onQuoteCreated}
          initialSelectedId={libraryOpenId}
        />
      )}
      {view === 'collections' && <Collections />}
      {view === 'notes' && (
        <Notes
          selectedId={notesSelectedId}
          onSelect={setNotesSelectedId}
          focusRequest={notesFocusNonce}
        />
      )}
      {view === 'ask' && <Ask />}
      {view === 'publish' && (
        <Drafts
          selectedId={draftsSelectedId}
          onSelect={setDraftsSelectedId}
          focusRequest={draftsFocusNonce}
          onOpenItem={openItem}
        />
      )}
      {view === 'settings' && <Settings onClose={() => setView('library')} />}
      </main>
    </div>
  )
}
