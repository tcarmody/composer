"""
Pydantic request/response schemas.
"""

from typing import Any, Literal

from pydantic import BaseModel, Field

from .repositories.collections import Collection, OutlineNode
from .repositories.drafts import Draft, DraftRevision, DraftSource
from .repositories.items import Item
from .repositories.notes import Note


class HealthResponse(BaseModel):
    status: str
    version: str
    schema_version: int
    auth_enabled: bool
    ingest_auth_enabled: bool
    commit: str = "unknown"
    # Entities this instance won't let a client change (READ_ONLY_ENTITIES): any of
    # note, draft, collection. The web app shows their editors read-only.
    read_only: list[str] = []


# The ingest models (IngestItem, IngestItemResponse, IngestBatchResponse) are
# the shared contract in dpcommon.ingest.


class SyncEntry(BaseModel):
    """One entity snapshot (or tombstone) pushed by a local Composer's
    sync worker to its cloud replica."""

    entity_type: Literal["item", "note", "draft", "collection"]
    entity_id: str
    op: Literal["upsert", "delete"]
    data: dict[str, Any] | None = None


class SyncApplyRequest(BaseModel):
    entries: list[SyncEntry]


class SyncApplyResponse(BaseModel):
    upserted: int
    deleted: int
    skipped: int


class ItemResponse(BaseModel):
    id: str
    source: str
    source_ref: str | None
    url: str | None
    title: str
    author: str | None
    published_at: str | None
    promoted_at: str
    content: str | None
    summary: str | None
    key_points: list[str]
    keywords: list[str]
    related_links: list[dict[str, Any]]
    metadata: dict[str, Any]
    archived_at: str | None
    # Newsletter briefs from DataPoints: [{"length", "tone", "content"}]
    briefs: list[dict[str, Any]] = []

    @classmethod
    def from_item(cls, item: Item) -> "ItemResponse":
        return cls(
            id=item.id,
            source=item.source,
            source_ref=item.source_ref,
            url=item.url,
            title=item.title,
            author=item.author,
            published_at=item.published_at,
            promoted_at=item.promoted_at,
            content=item.content,
            summary=item.summary,
            key_points=item.key_points,
            keywords=item.keywords,
            related_links=item.related_links,
            metadata=item.metadata,
            archived_at=item.archived_at,
            briefs=item.briefs,
        )


class ItemSummaryResponse(BaseModel):
    """Trimmed shape for list views — drops full content."""

    id: str
    source: str
    url: str | None
    title: str
    author: str | None
    published_at: str | None
    promoted_at: str
    summary: str | None
    key_points: list[str]
    keywords: list[str]
    archived_at: str | None

    @classmethod
    def from_item(cls, item: Item) -> "ItemSummaryResponse":
        return cls(
            id=item.id,
            source=item.source,
            url=item.url,
            title=item.title,
            author=item.author,
            published_at=item.published_at,
            promoted_at=item.promoted_at,
            summary=item.summary,
            key_points=item.key_points,
            keywords=item.keywords,
            archived_at=item.archived_at,
        )


class ItemListResponse(BaseModel):
    items: list[ItemSummaryResponse]
    total: int
    limit: int
    offset: int


class ItemPatchRequest(BaseModel):
    archived: bool | None = None


# ─── notes ──────────────────────────────────────────────

class NoteCreateRequest(BaseModel):
    title: str | None = None
    body: str = ""


class NotePatchRequest(BaseModel):
    title: str | None = None
    body: str | None = None


class NoteResponse(BaseModel):
    id: str
    title: str | None
    body: str
    created_at: str
    updated_at: str

    @classmethod
    def from_note(cls, note: Note) -> "NoteResponse":
        return cls(
            id=note.id,
            title=note.title,
            body=note.body,
            created_at=note.created_at,
            updated_at=note.updated_at,
        )


class NoteListResponse(BaseModel):
    notes: list[NoteResponse]
    total: int


# ─── drafts ─────────────────────────────────────────────

DraftStatus = Literal["wip", "final"]

# The publication a draft is for, which chooses the style checks it gets. "other" has none.
# The ids match the style checker's profile ids (vendor/style/profiles).
Publication = Literal["the-batch", "data-points", "andrews-letter", "other"]
PUBLICATION_NAMES: dict[str, str] = {
    "the-batch": "The Batch",
    "data-points": "Data Points",
    "andrews-letter": "Andrew's letter",
    "other": "Other",
}


class DraftCreateRequest(BaseModel):
    title: str | None = None
    body: str = ""
    status: DraftStatus = "wip"
    publication: Publication | None = None


# What made a body change sent by a client: the writer's own typing (the default), an AI
# Assist suggestion it accepted, or a fact-check correction it applied. Style, append, and
# restore have their own routes, which set their origin themselves.
PatchOrigin = Literal["edit", "assist", "factcheck"]


class DraftPatchRequest(BaseModel):
    title: str | None = None
    body: str | None = None
    status: DraftStatus | None = None
    origin: PatchOrigin = "edit"
    publication: Publication | None = None


class DraftResponse(BaseModel):
    id: str
    title: str | None
    body: str
    status: DraftStatus
    created_at: str
    updated_at: str
    # The Google Doc this draft was last sent to, if any
    google_doc_id: str | None = None
    google_doc_url: str | None = None
    publication: Publication | None = None

    @classmethod
    def from_draft(cls, draft: Draft) -> "DraftResponse":
        return cls(
            id=draft.id,
            title=draft.title,
            body=draft.body,
            status=draft.status,
            created_at=draft.created_at,
            updated_at=draft.updated_at,
            google_doc_id=draft.google_doc_id,
            google_doc_url=draft.google_doc_url,
            publication=draft.publication,
        )


class DraftListResponse(BaseModel):
    drafts: list[DraftResponse]
    total: int


class DraftAppendRequest(BaseModel):
    """Append text to a draft. Optionally records the source item that
    contributed the excerpt so the draft can list its sources later."""

    text: str
    item_id: str | None = None
    excerpt: str | None = None


class DraftSourceResponse(BaseModel):
    id: int
    draft_id: str
    item_id: str
    excerpt: str | None
    added_at: str
    item_title: str | None
    item_author: str | None
    item_url: str | None

    @classmethod
    def from_source(cls, s: DraftSource) -> "DraftSourceResponse":
        return cls(
            id=s.id,
            draft_id=s.draft_id,
            item_id=s.item_id,
            excerpt=s.excerpt,
            added_at=s.added_at,
            item_title=s.item_title,
            item_author=s.item_author,
            item_url=s.item_url,
        )


class DraftSourceAddRequest(BaseModel):
    """A cited quote dropped onto a draft: the article it cites, by URL, and the
    quoted text. The source is recorded when the library has that article."""

    url: str
    excerpt: str | None = None


class DraftSourceListResponse(BaseModel):
    sources: list[DraftSourceResponse]


class DraftRevisionSummary(BaseModel):
    """One earlier version, without its text: the History list."""

    id: int
    origin: Literal["edit", "style", "factcheck", "assist", "append", "restore", "sync"]
    created_at: str
    title: str | None
    word_count: int

    @classmethod
    def from_revision(cls, r: DraftRevision) -> "DraftRevisionSummary":
        return cls(id=r.id, origin=r.origin, created_at=r.created_at, title=r.title,
                   word_count=r.word_count)


class DraftRevisionListResponse(BaseModel):
    revisions: list[DraftRevisionSummary]


class DraftRevisionResponse(DraftRevisionSummary):
    body: str

    @classmethod
    def from_revision(cls, r: DraftRevision) -> "DraftRevisionResponse":
        return cls(id=r.id, origin=r.origin, created_at=r.created_at, title=r.title,
                   word_count=r.word_count, body=r.body)


AssistAction = Literal["rewrite", "expand", "summarize", "tighten", "audio"]


class DraftAssistRequest(BaseModel):
    action: AssistAction
    selection: str | None = None
    instructions: str | None = None


class AssistChangedFact(BaseModel):
    kind: str       # number | quotation | link | model name | proper name
    original: str   # "—" when the suggestion added it
    revised: str    # "—" when the suggestion dropped it
    detail: str


class AssistCheck(BaseModel):
    """The facts the suggestion changed (the style tool's Pass 7), filtered for the action."""
    clean: bool
    changes: list[AssistChangedFact] = []


class DraftAssistResponse(BaseModel):
    suggestion: str
    # None when the check couldn't run (no style tool installed, or it failed)
    check: AssistCheck | None = None


# ─── fact-check ────────────────────────────────────────


class DraftFactCheckRequest(BaseModel):
    selection: str | None = None


class ReadinessDismissRequest(BaseModel):
    claim_id: str
    dismissed: bool = True


# ─── collections ────────────────────────────────────────

MemberType = Literal["item", "note", "draft"]


class CollectionCreateRequest(BaseModel):
    name: str
    description: str | None = None
    default_publication: Publication | None = None


class CollectionPatchRequest(BaseModel):
    name: str | None = None
    description: str | None = None
    default_publication: Publication | None = None


class CollectionResponse(BaseModel):
    id: str
    name: str
    description: str | None
    created_at: str
    member_count: int
    default_publication: Publication | None = None

    @classmethod
    def from_collection(cls, c: Collection) -> "CollectionResponse":
        return cls(
            id=c.id,
            name=c.name,
            description=c.description,
            created_at=c.created_at,
            member_count=c.member_count,
            default_publication=c.default_publication,
        )


class AddMemberRequest(BaseModel):
    member_type: MemberType
    member_id: str


class ReorderRequest(BaseModel):
    members: list[tuple[MemberType, str]] = Field(
        ..., description="Ordered list of (member_type, member_id)"
    )


class CreateInlineNoteRequest(BaseModel):
    """Create a note and append it to a collection in one call."""

    title: str | None = None
    body: str = ""


class CompileCollectionRequest(BaseModel):
    """Compile a collection's members into a new draft."""

    title: str | None = None
    include_full_content: bool = False


class OutlineItemPayload(BaseModel):
    id: str
    title: str | None
    author: str | None
    summary: str | None
    published_at: str | None
    archived: bool


class OutlineNotePayload(BaseModel):
    id: str
    title: str | None
    body: str
    updated_at: str | None


class OutlineDraftPayload(BaseModel):
    id: str
    title: str | None
    body: str
    status: DraftStatus
    updated_at: str | None


class OutlineNodeResponse(BaseModel):
    member_type: MemberType
    member_id: str
    position: int
    item: OutlineItemPayload | None = None
    note: OutlineNotePayload | None = None
    draft: OutlineDraftPayload | None = None

    @classmethod
    def from_node(cls, n: OutlineNode) -> "OutlineNodeResponse":
        item_payload: OutlineItemPayload | None = None
        note_payload: OutlineNotePayload | None = None
        draft_payload: OutlineDraftPayload | None = None
        if n.member_type == "item":
            item_payload = OutlineItemPayload(
                id=n.member_id,
                title=n.item_title,
                author=n.item_author,
                summary=n.item_summary,
                published_at=n.item_published_at,
                archived=n.item_archived,
            )
        elif n.member_type == "note":
            note_payload = OutlineNotePayload(
                id=n.member_id,
                title=n.note_title,
                body=n.note_body or "",
                updated_at=n.note_updated_at,
            )
        elif n.member_type == "draft":
            draft_payload = OutlineDraftPayload(
                id=n.member_id,
                title=n.draft_title,
                body=n.draft_body or "",
                status=n.draft_status or "wip",  # type: ignore[arg-type]
                updated_at=n.draft_updated_at,
            )
        return cls(
            member_type=n.member_type,
            member_id=n.member_id,
            position=n.position,
            item=item_payload,
            note=note_payload,
            draft=draft_payload,
        )


class OutlineResponse(BaseModel):
    collection: CollectionResponse
    members: list[OutlineNodeResponse]


# ─── search ─────────────────────────────────────────────

SourceType = Literal["item", "note", "draft"]


class SearchRequest(BaseModel):
    query: str
    source_types: list[SourceType] | None = None
    limit: int = Field(10, ge=1, le=50)


class SearchHit(BaseModel):
    chunk_id: str
    source_type: SourceType
    source_id: str
    source_title: str | None
    source_url: str | None
    chunk_index: int
    content: str
    score: float
    bm25_rank: int | None = None
    vector_rank: int | None = None


class SearchResponse(BaseModel):
    query: str
    hits: list[SearchHit]
    vector_search_used: bool


class ChatMessage(BaseModel):
    role: Literal["user", "assistant"]
    content: str


class ChatRequest(BaseModel):
    query: str
    source_types: list[SourceType] | None = None
    limit: int = Field(8, ge=1, le=20)
    history: list[ChatMessage] = Field(default_factory=list)
