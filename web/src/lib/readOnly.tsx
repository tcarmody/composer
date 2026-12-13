import { useQuery } from '@tanstack/react-query'
import { Lock } from 'lucide-react'
import { getHealth, type ReadOnlyEntity } from './api'

// The cloud copy of Composer gets its notes, drafts, and collections from the Mac through sync,
// which would overwrite anything changed here, so the backend refuses those changes
// (READ_ONLY_ENTITIES) and reports which on /v1/health. Shares the header badge's query.
export function useReadOnly(entity: ReadOnlyEntity): boolean {
  const { data } = useQuery({ queryKey: ['health'], queryFn: getHealth, staleTime: 10_000 })
  return data?.read_only?.includes(entity) ?? false
}

const PLURAL: Record<ReadOnlyEntity, string> = {
  note: 'Notes',
  draft: 'Drafts',
  collection: 'Collections',
}

export function ReadOnlyBanner({ entity }: { entity: ReadOnlyEntity }) {
  return (
    <div
      className="flex items-center gap-2 px-3 py-2 text-xs text-muted-foreground bg-muted/60 border-b"
      title={`${PLURAL[entity]} come from Composer on your Mac. Changes made there sync here.`}
    >
      <Lock className="h-3 w-3 shrink-0" aria-hidden />
      <span className="truncate">Read-only here. Edit on your Mac.</span>
    </div>
  )
}
