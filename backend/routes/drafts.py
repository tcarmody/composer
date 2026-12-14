"""Drafts routes. X-API-Key guarded."""

import asyncio
import json
from dataclasses import asdict

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import StreamingResponse
from pydantic import BaseModel

from ..auth import verify_api_key
from ..read_only import writable
from ..config import get_chunks_repo, get_drafts_repo, get_items_repo, get_notes_repo
from ..repositories import DraftsRepository
from ..repositories.chunks import ChunksRepository
from ..repositories.items import ItemRepository
from ..repositories.drafts import body_hash
from ..repositories.notes import NotesRepository
from ..schemas import (
    AssistCheck,
    DraftAppendRequest,
    DraftAssistRequest,
    DraftAssistResponse,
    DraftCreateRequest,
    DraftFactCheckRequest,
    ReadinessDismissRequest,
    DraftListResponse,
    DraftPatchRequest,
    DraftResponse,
    DraftRevisionListResponse,
    DraftRevisionResponse,
    DraftRevisionSummary,
    DraftSourceAddRequest,
    DraftSourceListResponse,
    DraftSourceResponse,
)
from ..services.assist import AssistError, run_assist
from ..services.assist_check import check_assist
from ..services import exa_search, google_docs, style
from ..services.factcheck import LibraryPassage, library_finder, stream_factcheck_sse
from ..services.readiness import readiness
from ..services.search import hybrid_search
from ..services.indexer import deindex, index_draft

router = APIRouter(
    prefix="/drafts",
    tags=["drafts"],
    dependencies=[Depends(verify_api_key)],
)


@router.get("", response_model=DraftListResponse)
async def list_drafts(
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftListResponse:
    rows, total = drafts.list(limit=limit, offset=offset)
    return DraftListResponse(
        drafts=[DraftResponse.from_draft(d) for d in rows],
        total=total,
    )


@router.post("", response_model=DraftResponse, status_code=201, dependencies=[writable("draft")])
async def create_draft(
    payload: DraftCreateRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftResponse:
    draft = drafts.create(
        title=payload.title, body=payload.body, status=payload.status,
        publication=payload.publication,
    )
    asyncio.create_task(index_draft(draft))
    return DraftResponse.from_draft(draft)


@router.get("/{draft_id}", response_model=DraftResponse)
async def get_draft(
    draft_id: str,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftResponse:
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")
    return DraftResponse.from_draft(draft)


@router.patch("/{draft_id}", response_model=DraftResponse, dependencies=[writable("draft")])
async def patch_draft(
    draft_id: str,
    payload: DraftPatchRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftResponse:
    updated = drafts.update(
        draft_id,
        title=payload.title,
        body=payload.body,
        status=payload.status,
        origin=payload.origin,
        publication=payload.publication,
    )
    if not updated:
        raise HTTPException(status_code=404, detail="Draft not found")
    asyncio.create_task(index_draft(updated))
    return DraftResponse.from_draft(updated)


@router.delete("/{draft_id}", status_code=204, dependencies=[writable("draft")])
async def delete_draft(
    draft_id: str,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> None:
    if not drafts.delete(draft_id):
        raise HTTPException(status_code=404, detail="Draft not found")
    deindex("draft", draft_id)


@router.post("/{draft_id}/append", response_model=DraftResponse, dependencies=[writable("draft")])
async def append_draft(
    draft_id: str,
    payload: DraftAppendRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftResponse:
    updated = drafts.append_body(
        draft_id,
        text=payload.text,
        item_id=payload.item_id,
        excerpt=payload.excerpt,
    )
    if not updated:
        raise HTTPException(status_code=404, detail="Draft not found")
    asyncio.create_task(index_draft(updated))
    return DraftResponse.from_draft(updated)


@router.get("/{draft_id}/revisions", response_model=DraftRevisionListResponse)
async def list_draft_revisions(
    draft_id: str,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftRevisionListResponse:
    """The draft's earlier versions, newest first: when, what made the change, and how
    long the version was."""
    if drafts.get(draft_id) is None:
        raise HTTPException(status_code=404, detail="Draft not found")
    return DraftRevisionListResponse(
        revisions=[DraftRevisionSummary.from_revision(r) for r in drafts.list_revisions(draft_id)]
    )


@router.get("/{draft_id}/revisions/{revision_id}", response_model=DraftRevisionResponse)
async def get_draft_revision(
    draft_id: str,
    revision_id: int,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftRevisionResponse:
    revision = drafts.get_revision(draft_id, revision_id)
    if revision is None:
        raise HTTPException(status_code=404, detail="Revision not found")
    return DraftRevisionResponse.from_revision(revision)


@router.post("/{draft_id}/revisions/{revision_id}/restore", response_model=DraftResponse, dependencies=[writable("draft")])
async def restore_draft_revision(
    draft_id: str,
    revision_id: int,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftResponse:
    """Put an earlier version back. The version it replaces becomes a revision itself, so
    the restore can be undone the same way."""
    restored = drafts.restore(draft_id, revision_id)
    if restored is None:
        raise HTTPException(status_code=404, detail="Revision not found")
    asyncio.create_task(index_draft(restored))
    return DraftResponse.from_draft(restored)


@router.get("/{draft_id}/sources", response_model=DraftSourceListResponse)
async def list_draft_sources(
    draft_id: str,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftSourceListResponse:
    if drafts.get(draft_id) is None:
        raise HTTPException(status_code=404, detail="Draft not found")
    rows = drafts.list_sources(draft_id)
    return DraftSourceListResponse(
        sources=[DraftSourceResponse.from_source(s) for s in rows]
    )


@router.post("/{draft_id}/sources", response_model=DraftSourceListResponse, dependencies=[writable("draft")])
async def add_draft_source(
    draft_id: str,
    payload: DraftSourceAddRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftSourceListResponse:
    """A cited quote dropped onto the draft joins its Sources, as Quote to Draft
    does. Answers with the draft's sources either way."""
    if drafts.get(draft_id) is None:
        raise HTTPException(status_code=404, detail="Draft not found")
    drafts.add_source_by_url(draft_id, url=payload.url, excerpt=payload.excerpt)
    return DraftSourceListResponse(
        sources=[DraftSourceResponse.from_source(s) for s in drafts.list_sources(draft_id)]
    )


@router.delete("/{draft_id}/sources/{source_id}", status_code=204, dependencies=[writable("draft")])
async def delete_draft_source(
    draft_id: str,
    source_id: int,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> None:
    if not drafts.remove_source(draft_id, source_id):
        raise HTTPException(status_code=404, detail="Source not found")


@router.post("/{draft_id}/assist", response_model=DraftAssistResponse)
async def assist_draft(
    draft_id: str,
    payload: DraftAssistRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftAssistResponse:
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")
    try:
        suggestion = await run_assist(
            action=payload.action,
            draft_body=draft.body,
            selection=payload.selection,
            instructions=payload.instructions,
        )
    except AssistError as e:
        raise HTTPException(status_code=502, detail=str(e)) from e
    # Check against what the model was asked to revise: the selection, else the whole draft
    before = payload.selection if payload.selection and payload.selection.strip() else draft.body
    check = check_assist(payload.action, before, suggestion)
    return DraftAssistResponse(
        suggestion=suggestion,
        check=AssistCheck.model_validate(asdict(check)) if check else None,
    )


def _library_finder(
    draft_id: str,
    drafts: DraftsRepository,
    chunks: ChunksRepository,
    items: ItemRepository,
    notes: NotesRepository,
):
    """The fact-check's library search: the draft's own sources first, then the library."""

    async def search_library(claim: str, limit: int) -> list[LibraryPassage]:
        hits, _ = await hybrid_search(
            query=claim, source_types=["item"], limit=limit,
            chunks_repo=chunks, items_repo=items, notes_repo=notes, drafts_repo=drafts,
        )
        return [
            LibraryPassage(
                item_id=h.chunk.source_id,
                title=h.source_title or "Untitled item",
                url=h.source_url,
                text=h.chunk.content,
            )
            for h in hits
        ]

    return library_finder(
        source_item_ids=[s.item_id for s in drafts.list_sources(draft_id)],
        search=search_library,
    )


_SSE_HEADERS = {"Cache-Control": "no-cache", "X-Accel-Buffering": "no"}


@router.post("/{draft_id}/factcheck")
async def factcheck_draft(
    draft_id: str,
    payload: DraftFactCheckRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
    chunks: ChunksRepository = Depends(get_chunks_repo),
    items: ItemRepository = Depends(get_items_repo),
    notes: NotesRepository = Depends(get_notes_repo),
) -> StreamingResponse:
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")
    whole_draft = not (payload.selection or "").strip()
    return StreamingResponse(
        stream_factcheck_sse(
            draft_body=draft.body,
            selection=payload.selection,
            find_evidence=_library_finder(draft_id, drafts, chunks, items, notes),
            search_web=exa_search.searcher(),
            # A whole-draft check is kept for the Ready tab; a selection's isn't
            on_done=(
                (lambda result: drafts.record_factcheck(draft_id, body=draft.body, result=result))
                if whole_draft else None
            ),
        ),
        media_type="text/event-stream",
        headers=_SSE_HEADERS,
    )


@router.get("/{draft_id}/readiness")
async def get_readiness(
    draft_id: str,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> dict:
    """What's still open before the draft is published, from the checks already run."""
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")
    return readiness(draft, drafts.last_factcheck(draft_id), style.summary(draft))


@router.post("/{draft_id}/readiness")
async def run_readiness(
    draft_id: str,
    drafts: DraftsRepository = Depends(get_drafts_repo),
    chunks: ChunksRepository = Depends(get_chunks_repo),
    items: ItemRepository = Depends(get_items_repo),
    notes: NotesRepository = Depends(get_notes_repo),
) -> StreamingResponse:
    """Runs the whole-draft fact-check if it's missing or out of date, streaming its
    events, then sends a `readiness` event with the same payload as GET."""
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")

    async def stream():
        run = drafts.last_factcheck(draft_id)
        if run is None or run.body_hash != body_hash(draft.body):
            async for chunk in stream_factcheck_sse(
                draft_body=draft.body,
                selection=None,
                find_evidence=_library_finder(draft_id, drafts, chunks, items, notes),
                search_web=exa_search.searcher(),
                on_done=lambda result: drafts.record_factcheck(
                    draft_id, body=draft.body, result=result
                ),
            ):
                yield chunk
        current = drafts.get(draft_id)
        if current is not None:
            payload = readiness(current, drafts.last_factcheck(draft_id), style.summary(current))
            yield f"event: readiness\ndata: {json.dumps(payload)}\n\n".encode()

    return StreamingResponse(stream(), media_type="text/event-stream", headers=_SSE_HEADERS)


@router.post("/{draft_id}/readiness/dismiss")
async def dismiss_issue(
    draft_id: str,
    payload: ReadinessDismissRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> dict:
    """Set a fact-check claim aside (or bring it back), and return the readiness."""
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")
    run = drafts.dismiss_claim(draft_id, payload.claim_id, payload.dismissed)
    if run is None:
        raise HTTPException(status_code=409, detail="This draft hasn't been fact-checked")
    return readiness(draft, run)


class GoogleDocRequest(BaseModel):
    # The draft was sent before: True replaces that Doc's text; False answers 409 with
    # its link, so the app can ask first
    replace: bool = False


@router.post("/{draft_id}/google-doc", response_model=DraftResponse, dependencies=[writable("draft")])
async def send_to_google_docs(
    draft_id: str,
    payload: GoogleDocRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> DraftResponse:
    """Send the draft to Google Docs: a new Doc in the "Composer drafts" folder, or, with
    replace, new text in the Doc it was sent to before."""
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")
    if draft.google_doc_id and not payload.replace:
        raise HTTPException(status_code=409, detail={
            "code": "google_doc_exists",
            "message": "This draft is already in Google Docs. Replace that Doc's text?",
            "url": draft.google_doc_url,
        })
    try:
        sent = await google_docs.send_draft(
            title=(draft.title or "").strip() or "Untitled draft",
            body=draft.body,
            existing_doc_id=draft.google_doc_id,
        )
    except google_docs.GoogleError as exc:
        raise HTTPException(status_code=exc.status, detail={"code": exc.code, "message": str(exc)})
    updated = drafts.set_google_doc(draft_id, sent.doc_id, sent.url)
    return DraftResponse.from_draft(updated)
