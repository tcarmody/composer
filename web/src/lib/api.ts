const API_KEY = import.meta.env.VITE_COMPOSER_API_KEY ?? ''

export class ApiError extends Error {
  constructor(public status: number, message: string) {
    super(message)
  }
}

async function apiRequest<T>(path: string, init: RequestInit = {}): Promise<T> {
  const headers = new Headers(init.headers)
  if (init.body && !headers.has('Content-Type')) {
    headers.set('Content-Type', 'application/json')
  }
  if (API_KEY) headers.set('X-API-Key', API_KEY)

  const res = await fetch(`/api${path}`, { ...init, headers })
  if (!res.ok) {
    const body = await res.text().catch(() => res.statusText)
    throw new ApiError(res.status, body || res.statusText)
  }
  if (res.status === 204) return undefined as T
  return res.json() as Promise<T>
}

export const api = {
  get: <T>(path: string) => apiRequest<T>(path),
  post: <T>(path: string, body: unknown) =>
    apiRequest<T>(path, { method: 'POST', body: JSON.stringify(body) }),
  put: <T>(path: string, body: unknown) =>
    apiRequest<T>(path, { method: 'PUT', body: JSON.stringify(body) }),
  patch: <T>(path: string, body: unknown) =>
    apiRequest<T>(path, { method: 'PATCH', body: JSON.stringify(body) }),
  delete: <T>(path: string) => apiRequest<T>(path, { method: 'DELETE' }),
}

// ─── health ───────────────────────────────────────────

export interface HealthResponse {
  status: string
  version: string
  schema_version: number
  auth_enabled: boolean
  ingest_auth_enabled: boolean
  commit?: string
  /** What this copy won't let you change; the cloud copy of a Mac-synced instance. */
  read_only?: ReadOnlyEntity[]
}

export type ReadOnlyEntity = 'note' | 'draft' | 'collection'

export const getHealth = () => api.get<HealthResponse>('/v1/health')

// ─── settings ─────────────────────────────────────────

export interface LLMKeyStatus {
  set: boolean
  source: 'file' | 'env' | null
}

export interface LLMKeysResponse {
  keys: Record<string, LLMKeyStatus>
}

export const getLLMKeys = () =>
  api.get<LLMKeysResponse>('/v1/settings/llm-keys')

export const setLLMKeys = (payload: Partial<Record<string, string>>) =>
  api.put<LLMKeysResponse>('/v1/settings/llm-keys', payload)

export const clearLLMKey = (name: string) =>
  api.delete<LLMKeysResponse>(`/v1/settings/llm-keys/${name}`)

// ─── items ────────────────────────────────────────────

export interface RelatedLink {
  url: string
  title?: string | null
  score?: number | null
}

export interface ItemSummary {
  id: string
  source: string
  url: string | null
  title: string
  author: string | null
  published_at: string | null
  promoted_at: string
  summary: string | null
  key_points: string[]
  keywords: string[]
  archived_at: string | null
}

export interface Item extends ItemSummary {
  source_ref: string | null
  content: string | null
  related_links: RelatedLink[]
  metadata: Record<string, unknown>
}

export interface ItemList {
  items: ItemSummary[]
  total: number
  limit: number
  offset: number
}

export interface ListItemsParams {
  q?: string
  archived?: boolean | null
  limit?: number
  offset?: number
}

export function listItems(params: ListItemsParams = {}): Promise<ItemList> {
  const qs = new URLSearchParams()
  if (params.q) qs.set('q', params.q)
  if (params.archived === null) qs.set('archived', '')
  else if (params.archived !== undefined) qs.set('archived', String(params.archived))
  if (params.limit !== undefined) qs.set('limit', String(params.limit))
  if (params.offset !== undefined) qs.set('offset', String(params.offset))
  const query = qs.toString()
  return api.get<ItemList>(`/items${query ? `?${query}` : ''}`)
}

export const getItem = (id: string) => api.get<Item>(`/items/${id}`)

export const setItemArchived = (id: string, archived: boolean) =>
  api.patch<Item>(`/items/${id}`, { archived })

export const deleteItem = (id: string) => api.delete<void>(`/items/${id}`)

// ─── notes ────────────────────────────────────────────

export interface Note {
  id: string
  title: string | null
  body: string
  created_at: string
  updated_at: string
}

export interface NoteList {
  notes: Note[]
  total: number
}

export const listNotes = (limit = 100, offset = 0) =>
  api.get<NoteList>(`/notes?limit=${limit}&offset=${offset}`)

export const getNote = (id: string) => api.get<Note>(`/notes/${id}`)

export const createNote = (body: { title?: string | null; body?: string }) =>
  api.post<Note>('/notes', body)

export const patchNote = (
  id: string,
  body: { title?: string | null; body?: string }
) => api.patch<Note>(`/notes/${id}`, body)

export const deleteNote = (id: string) => api.delete<void>(`/notes/${id}`)

// ─── drafts ───────────────────────────────────────────

export type DraftStatus = 'wip' | 'final'

/** The publication a draft is for, which chooses its style checks. Other has none. */
export type Publication = 'the-batch' | 'data-points' | 'andrews-letter' | 'other'

export const PUBLICATIONS: { id: Publication; name: string }[] = [
  { id: 'the-batch', name: 'The Batch' },
  { id: 'data-points', name: 'Data Points' },
  { id: 'andrews-letter', name: "Andrew's letter" },
  { id: 'other', name: 'Other' },
]

export interface Draft {
  id: string
  title: string | null
  body: string
  status: DraftStatus
  created_at: string
  updated_at: string
  publication?: Publication | null
}

export interface DraftList {
  drafts: Draft[]
  total: number
}

export const listDrafts = (limit = 100, offset = 0) =>
  api.get<DraftList>(`/drafts?limit=${limit}&offset=${offset}`)

export const getDraft = (id: string) => api.get<Draft>(`/drafts/${id}`)

export const createDraft = (body: {
  title?: string | null
  body?: string
  status?: DraftStatus
  publication?: Publication | null
}) => api.post<Draft>('/drafts', body)

export const patchDraft = (
  id: string,
  body: {
    title?: string | null
    body?: string
    status?: DraftStatus
    publication?: Publication
  }
) => api.patch<Draft>(`/drafts/${id}`, body)

// What made a change to a draft's body. A revision is the version a change replaced.
export type DraftChangeOrigin =
  | 'edit'
  | 'style'
  | 'factcheck'
  | 'assist'
  | 'append'
  | 'restore'
  | 'sync'

export interface DraftRevisionSummary {
  id: number
  origin: DraftChangeOrigin
  created_at: string
  title: string | null
  word_count: number
}

export interface DraftRevision extends DraftRevisionSummary {
  body: string
}

export const listDraftRevisions = (draftId: string) =>
  api.get<{ revisions: DraftRevisionSummary[] }>(`/drafts/${draftId}/revisions`)

export const getDraftRevision = (draftId: string, revisionId: number) =>
  api.get<DraftRevision>(`/drafts/${draftId}/revisions/${revisionId}`)

// Puts an earlier version back; the version it replaces becomes a revision itself.
export const restoreDraftRevision = (draftId: string, revisionId: number) =>
  api.post<Draft>(`/drafts/${draftId}/revisions/${revisionId}/restore`, {})

export const deleteDraft = (id: string) => api.delete<void>(`/drafts/${id}`)

// ─── fact-check streaming ─────────────────────────────

export type FactCheckVerdict =
  | 'supported'
  | 'contradicted'
  | 'unverified'
  | 'needs_context'

export interface FactCheckSource {
  title: string
  url: string
  snippet: string | null
  /** 'library': a passage from an item in the writer's library (item_id set) */
  kind?: 'library' | 'web'
  item_id?: string | null
}

/** What the writer's library says about a claim, alongside the web verdict. */
export interface FactCheckLibraryFinding {
  verdict: FactCheckVerdict
  explanation: string
  suggested_correction: string | null
  sources: FactCheckSource[]
}

export interface FactCheckExtractedClaim {
  id: string
  claim: string
  kind: string | null
  offset: number | null
  length: number | null
}

export type FactCheckStreamEvent =
  | { type: 'extracted'; claims: FactCheckExtractedClaim[] }
  | {
      type: 'verdict'
      claim_id: string
      verdict: FactCheckVerdict
      explanation: string
      suggested_correction: string | null
      sources: FactCheckSource[]
      library: FactCheckLibraryFinding | null
    }
  | {
      type: 'done'
      model_used: string
      /** Claims the library bore on */
      found_in_library: number
      /** Claims found past the cap, most important first, that weren't checked */
      unchecked: string[]
    }
  | { type: 'error'; message: string; claim_id?: string }

// ─── readiness ────────────────────────────────────────

/** An open issue from the last whole-draft fact-check. */
export interface ReadinessIssue {
  id: string
  check: 'factcheck'
  claim_id: string
  text: string
  /** Where the claim was when it was checked; may have moved if the check is out of date */
  offset: number | null
  length: number | null
  status: 'checked' | 'failed'
  verdict: FactCheckVerdict | null
  library_verdict: FactCheckVerdict | null
  reason: string
  suggested_correction: string | null
  dismissed: boolean
}

export interface Readiness {
  /** The fact-check is current and nothing it found is still open */
  ready: boolean
  open: number
  factcheck:
    | { status: 'never' }
    | {
        status: 'current' | 'stale'
        checked_at: string
        claims_checked: number
        found_in_library: number
        unchecked: string[]
      }
  style: {
    status:
      | 'no_publication'
      | 'not_applicable'
      | 'no_profile'
      | 'no_guide'
      | 'never'
      | 'stale'
      | 'current'
    open: number
    running?: boolean
    reason: string
  }
  issues: ReadinessIssue[]
  /** What wasn't checked, in plain words */
  gaps: string[]
}

export const getReadiness = (draftId: string) =>
  api.get<Readiness>(`/drafts/${draftId}/readiness`)

export const dismissReadinessIssue = (draftId: string, claimId: string, dismissed: boolean) =>
  api.post<Readiness>(`/drafts/${draftId}/readiness/dismiss`, {
    claim_id: claimId,
    dismissed,
  })

export type ReadinessStreamEvent =
  | { type: 'extracted'; count: number }
  | { type: 'checked' }
  | { type: 'readiness'; readiness: Readiness }
  | { type: 'error'; message: string }

/** Runs whatever check is missing or out of date, then reports readiness. */
export async function* streamReadiness(
  draftId: string,
  signal?: AbortSignal
): AsyncGenerator<ReadinessStreamEvent> {
  const headers = new Headers({ Accept: 'text/event-stream' })
  if (API_KEY) headers.set('X-API-Key', API_KEY)
  const res = await fetch(`/api/drafts/${draftId}/readiness`, {
    method: 'POST',
    headers,
    signal,
  })
  if (!res.ok || !res.body) {
    const text = await res.text().catch(() => res.statusText)
    throw new ApiError(res.status, text || res.statusText)
  }
  const reader = res.body.getReader()
  const decoder = new TextDecoder()
  let buffer = ''
  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      buffer += decoder.decode(value, { stream: true })
      let sep = buffer.indexOf('\n\n')
      while (sep >= 0) {
        const record = buffer.slice(0, sep)
        buffer = buffer.slice(sep + 2)
        sep = buffer.indexOf('\n\n')
        if (record.startsWith('event: readiness')) {
          const data = record.slice(record.indexOf('data:') + 5).trim()
          yield { type: 'readiness', readiness: JSON.parse(data) as Readiness }
          continue
        }
        const event = parseFactCheckRecord(record)
        if (event?.type === 'extracted') yield { type: 'extracted', count: event.claims.length }
        else if (event?.type === 'verdict') yield { type: 'checked' }
        else if (event?.type === 'error' && event.claim_id) yield { type: 'checked' }
        else if (event?.type === 'error') yield { type: 'error', message: event.message }
      }
    }
  } finally {
    reader.releaseLock()
  }
}

export interface StreamFactCheckParams {
  draftId: string
  selection?: string | null
  signal?: AbortSignal
}

export async function* streamFactCheck(
  params: StreamFactCheckParams
): AsyncGenerator<FactCheckStreamEvent> {
  const headers = new Headers({
    'Content-Type': 'application/json',
    Accept: 'text/event-stream',
  })
  if (API_KEY) headers.set('X-API-Key', API_KEY)

  const res = await fetch(`/api/drafts/${params.draftId}/factcheck`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ selection: params.selection ?? null }),
    signal: params.signal,
  })

  if (!res.ok || !res.body) {
    const text = await res.text().catch(() => res.statusText)
    throw new ApiError(res.status, text || res.statusText)
  }

  const reader = res.body.getReader()
  const decoder = new TextDecoder()
  let buffer = ''

  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      buffer += decoder.decode(value, { stream: true })
      let sep = buffer.indexOf('\n\n')
      while (sep >= 0) {
        const record = buffer.slice(0, sep)
        buffer = buffer.slice(sep + 2)
        const event = parseFactCheckRecord(record)
        if (event) yield event
        sep = buffer.indexOf('\n\n')
      }
    }
  } finally {
    reader.releaseLock()
  }
}

function parseFactCheckRecord(record: string): FactCheckStreamEvent | null {
  let name: string | null = null
  let data = ''
  for (const raw of record.split('\n')) {
    const line = raw.replace(/\r$/, '')
    if (line.startsWith('event:')) {
      name = line.slice('event:'.length).trim()
    } else if (line.startsWith('data:')) {
      const chunk = line.slice('data:'.length).trim()
      data = data ? `${data}\n${chunk}` : chunk
    }
  }
  if (!name || !data) return null
  let json: Record<string, unknown>
  try {
    json = JSON.parse(data)
  } catch {
    return null
  }
  switch (name) {
    case 'extracted':
      return {
        type: 'extracted',
        claims: (json.claims as FactCheckExtractedClaim[]) ?? [],
      }
    case 'verdict':
      return {
        type: 'verdict',
        claim_id: (json.claim_id as string) ?? '',
        verdict: (json.verdict as FactCheckVerdict) ?? 'unverified',
        explanation: (json.explanation as string) ?? '',
        suggested_correction:
          (json.suggested_correction as string | null) ?? null,
        sources: (json.sources as FactCheckSource[]) ?? [],
        library: (json.library as FactCheckLibraryFinding | null) ?? null,
      }
    case 'done':
      return {
        type: 'done',
        model_used: (json.model_used as string) ?? '',
        found_in_library: (json.found_in_library as number) ?? 0,
        unchecked: (json.unchecked as string[]) ?? [],
      }
    case 'error':
      return {
        type: 'error',
        message: (json.message as string) ?? 'Unknown error',
        claim_id: (json.claim_id as string | undefined) ?? undefined,
      }
    default:
      return null
  }
}

// ─── collections ──────────────────────────────────────

// ─── style check ──────────────────────────────────────
// The Batch style checker run on a draft: see backend/services/style.py.

export interface StyleFix {
  id: string
  start: number
  end: number
  before: string
  after: string
  rule_id: string
  guide: string
  why: string
  location: string | null
  reverted: boolean
}

export type StyleFlagStatus = 'open' | 'approved' | 'edited' | 'dismissed'

export interface StyleFlag {
  id: string
  passage: string
  proposal: string
  why: string
  note: string | null
  guide: string
  pass: string
  location: string | null
  confidence: string | null
  status: StyleFlagStatus
  resolution: string | null
  deletion: boolean
  anchored: boolean
  query_only: boolean
  settled_by: number | null
}

export interface StyleReading {
  state: 'running' | 'done' | 'failed'
  phase: string
  pending: string[]
  done: string[]
  error: string
}

export interface StyleDiscord {
  section: string
  with?: string[]
  problem: string
  needs?: string
}

export interface StyleRewriting {
  state: 'idle' | 'running' | 'done' | 'failed'
  phase: string
  error: string
  sections: number
  accord: StyleDiscord[]
  accord_after: StyleDiscord[]
}

export interface StyleCheck {
  id: string
  draft_id: string
  genre: { genre: string; confident?: boolean; conflict?: string | null }
  fixes: StyleFix[]
  flags: StyleFlag[]
  notes: string[]
  pass_errors: Record<string, string>
  reading: StyleReading
  rewriting: StyleRewriting
  verification: {
    clean: boolean
    discrepancies: { kind: string; detail: string; severity: string }[]
  } | null
  plan: { id: string | null; label: string } | null
  stale: boolean
  applied: boolean
  version: number
  /** Where each fix and flag sits in the draft's Markdown, as [start, end). */
  markdown_spans: Record<string, [number, number] | null>
}

export interface StylePlan {
  id: string
  label: string
  available: boolean
  why_not: string
}

export interface StylePlans {
  /** Every publication, and whether the checker has a style guide for it yet */
  publications: { id: Publication; name: string; checkable: boolean }[]
  plans: StylePlan[]
  default: string
  guide: { name: string; bundled: boolean; entries: number }
}

export interface StyleApplyResult {
  draft: Draft
  not_applied: { start: number; end: number; was: string; now: string }[]
}

export type StyleFlagAction =
  | 'approve'
  | 'dismiss'
  | 'settle'
  | 'edit'
  | 'reopen'
  | 'regenerate'

export const getStylePlans = () => api.get<StylePlans>('/style/plans')

export interface RuleFigures {
  shown: number
  approved: number
  edited: number
  dismissed: number
  decided: number
  /** Approved or edited, out of those decided; null before any decision */
  acceptance_rate: number | null
  dismissal_rate: number | null
}

export interface RuleStats {
  rules: {
    rule_id: string
    guide: string
    all_time: RuleFigures
    last_30_days: RuleFigures
  }[]
  threshold: number
}

/** How often each rule's flags were shown, approved, edited, and dismissed. */
export const getStyleRuleStats = (publication: Publication = 'the-batch') =>
  api.get<RuleStats>(`/style/rules/stats?publication=${publication}`)

export const getStyleCheck = (draftId: string) =>
  api.get<StyleCheck>(`/drafts/${draftId}/style`)

export const decideStyleFlag = (
  draftId: string,
  flagId: string,
  action: StyleFlagAction,
  extra: { text?: string; complaint?: string } = {}
) =>
  api.post<StyleCheck>(`/drafts/${draftId}/style/flags/${flagId}`, {
    action,
    ...extra,
  })

export const revertStyleFix = (draftId: string, fixId: string, reverted: boolean) =>
  api.post<StyleCheck>(`/drafts/${draftId}/style/fixes/${fixId}`, { reverted })

export const rewriteStyleSections = (draftId: string) =>
  api.post<StyleCheck>(`/drafts/${draftId}/style/rewrite`, {})

export const applyStyleCheck = (draftId: string) =>
  api.post<StyleApplyResult>(`/drafts/${draftId}/style/apply`, {})

/** The backend's own sentence for a refusal, rather than its JSON. */
export function errorDetail(e: unknown): string {
  if (e instanceof ApiError) {
    try {
      const detail = (JSON.parse(e.message) as { detail?: unknown }).detail
      if (typeof detail === 'string') return detail
    } catch {
      // not JSON: fall through
    }
    return e.message
  }
  return (e as Error)?.message ?? String(e)
}

export type StyleStreamEvent =
  | { type: 'started'; check: StyleCheck }
  | {
      type: 'progress'
      reading: StyleReading
      rewriting: StyleRewriting
      version: number
    }
  | { type: 'done'; check: StyleCheck }

/**
 * Start a style check. The backend answers once the mechanical fixes are made
 * (`started`), reports as the reading passes come back (`progress`), and sends
 * the whole check again when they have finished (`done`).
 */
export async function* streamStyleCheck(params: {
  draftId: string
  plan?: string | null
  /** A new check even if the draft hasn't changed; otherwise the last one is resumed */
  fresh?: boolean
  signal?: AbortSignal
}): AsyncGenerator<StyleStreamEvent> {
  const headers = new Headers({
    'Content-Type': 'application/json',
    Accept: 'text/event-stream',
  })
  if (API_KEY) headers.set('X-API-Key', API_KEY)

  const res = await fetch(`/api/drafts/${params.draftId}/style`, {
    method: 'POST',
    headers,
    body: JSON.stringify({
      ...(params.plan ? { plan: params.plan } : {}),
      ...(params.fresh ? { fresh: true } : {}),
    }),
    signal: params.signal,
  })
  if (!res.ok || !res.body) {
    const text = await res.text().catch(() => res.statusText)
    throw new ApiError(res.status, text || res.statusText)
  }

  const reader = res.body.getReader()
  const decoder = new TextDecoder()
  let buffer = ''
  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      buffer += decoder.decode(value, { stream: true })
      let sep = buffer.indexOf('\n\n')
      while (sep >= 0) {
        const record = buffer.slice(0, sep)
        buffer = buffer.slice(sep + 2)
        const event = parseStyleRecord(record)
        if (event) yield event
        sep = buffer.indexOf('\n\n')
      }
    }
  } finally {
    reader.releaseLock()
  }
}

function parseStyleRecord(record: string): StyleStreamEvent | null {
  let name: string | null = null
  let data = ''
  for (const raw of record.split('\n')) {
    const line = raw.replace(/\r$/, '')
    if (line.startsWith('event:')) name = line.slice('event:'.length).trim()
    else if (line.startsWith('data:')) {
      const chunk = line.slice('data:'.length).trim()
      data = data ? `${data}\n${chunk}` : chunk
    }
  }
  if (!name || !data) return null
  let json: Record<string, unknown>
  try {
    json = JSON.parse(data)
  } catch {
    return null
  }
  switch (name) {
    case 'started':
    case 'done':
      return { type: name, check: json as unknown as StyleCheck }
    case 'progress':
      return {
        type: 'progress',
        reading: json.reading as StyleReading,
        rewriting: json.rewriting as StyleRewriting,
        version: json.version as number,
      }
    default:
      return null
  }
}

export type MemberType = 'item' | 'note' | 'draft'

export interface Collection {
  id: string
  name: string
  description: string | null
  created_at: string
  member_count: number
  /** The publication drafts compiled from it start with */
  default_publication?: Publication | null
}

export interface OutlineItemPayload {
  id: string
  title: string | null
  author: string | null
  summary: string | null
  published_at: string | null
  archived: boolean
}

export interface OutlineNotePayload {
  id: string
  title: string | null
  body: string
  updated_at: string | null
}

export interface OutlineNode {
  member_type: MemberType
  member_id: string
  position: number
  item: OutlineItemPayload | null
  note: OutlineNotePayload | null
}

export interface Outline {
  collection: Collection
  members: OutlineNode[]
}

export const listCollections = () => api.get<Collection[]>('/collections')

export const createCollection = (body: {
  name: string
  description?: string | null
}) => api.post<Collection>('/collections', body)

export const getCollection = (id: string) =>
  api.get<Outline>(`/collections/${id}`)

export const patchCollection = (
  id: string,
  body: {
    name?: string | null
    description?: string | null
    default_publication?: Publication
  }
) => api.patch<Collection>(`/collections/${id}`, body)

export const deleteCollection = (id: string) =>
  api.delete<void>(`/collections/${id}`)

export const addCollectionMember = (
  id: string,
  body: { member_type: MemberType; member_id: string }
) => api.post<Outline>(`/collections/${id}/members`, body)

export const createInlineNote = (
  id: string,
  body: { title?: string | null; body?: string }
) => api.post<Outline>(`/collections/${id}/notes`, body)

export const removeCollectionMember = (
  id: string,
  memberType: MemberType,
  memberId: string
) => api.delete<void>(`/collections/${id}/members/${memberType}/${memberId}`)

export const reorderCollection = (
  id: string,
  members: Array<[MemberType, string]>
) => api.post<Outline>(`/collections/${id}/reorder`, { members })

// ─── chat ─────────────────────────────────────────────

export type ChatSourceType = 'item' | 'note' | 'draft'

export interface Citation {
  index: number
  chunk_id: string
  source_type: string
  source_id: string
  source_title: string | null
  source_url: string | null
  chunk_index: number
  snippet: string
}

export type ChatStreamEvent =
  | { type: 'citations'; citations: Citation[]; vector_search_used: boolean }
  | { type: 'delta'; text: string }
  | { type: 'done'; stop_reason: string | null }
  | { type: 'error'; message: string }

export interface ChatHistoryMessage {
  role: 'user' | 'assistant'
  content: string
}

export interface StreamChatParams {
  query: string
  sourceTypes?: ChatSourceType[] | null
  limit?: number
  history?: ChatHistoryMessage[]
  signal?: AbortSignal
}

export async function* streamChat(
  params: StreamChatParams
): AsyncGenerator<ChatStreamEvent> {
  const headers = new Headers({
    'Content-Type': 'application/json',
    Accept: 'text/event-stream',
  })
  if (API_KEY) headers.set('X-API-Key', API_KEY)

  const body: Record<string, unknown> = {
    query: params.query,
    limit: params.limit ?? 8,
  }
  if (params.sourceTypes && params.sourceTypes.length > 0) {
    body.source_types = params.sourceTypes
  }
  if (params.history && params.history.length > 0) {
    body.history = params.history
  }

  const res = await fetch('/api/v1/chat', {
    method: 'POST',
    headers,
    body: JSON.stringify(body),
    signal: params.signal,
  })

  if (!res.ok || !res.body) {
    const text = await res.text().catch(() => res.statusText)
    throw new ApiError(res.status, text || res.statusText)
  }

  const reader = res.body.getReader()
  const decoder = new TextDecoder()
  let buffer = ''

  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      buffer += decoder.decode(value, { stream: true })
      // SSE records are separated by a blank line (\n\n)
      let sep = buffer.indexOf('\n\n')
      while (sep >= 0) {
        const record = buffer.slice(0, sep)
        buffer = buffer.slice(sep + 2)
        const event = parseSseRecord(record)
        if (event) yield event
        sep = buffer.indexOf('\n\n')
      }
    }
  } finally {
    reader.releaseLock()
  }
}

function parseSseRecord(record: string): ChatStreamEvent | null {
  let name: string | null = null
  let data = ''
  for (const raw of record.split('\n')) {
    const line = raw.replace(/\r$/, '')
    if (line.startsWith('event:')) {
      name = line.slice('event:'.length).trim()
    } else if (line.startsWith('data:')) {
      const chunk = line.slice('data:'.length).trim()
      data = data ? `${data}\n${chunk}` : chunk
    }
  }
  if (!name || !data) return null
  let json: Record<string, unknown>
  try {
    json = JSON.parse(data)
  } catch {
    return null
  }
  switch (name) {
    case 'citations':
      return {
        type: 'citations',
        citations: (json.citations as Citation[]) ?? [],
        vector_search_used: Boolean(json.vector_search_used),
      }
    case 'delta':
      return { type: 'delta', text: (json.text as string) ?? '' }
    case 'done':
      return {
        type: 'done',
        stop_reason: (json.stop_reason as string | null) ?? null,
      }
    case 'error':
      return {
        type: 'error',
        message: (json.message as string) ?? 'Unknown error',
      }
    default:
      return null
  }
}
