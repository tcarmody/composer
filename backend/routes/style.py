"""Style-check routes: The Batch style checker run on a draft. X-API-Key guarded.

    GET    /style/plans                          model choices, the default, the guide in use,
                                                 the publications, and the checker's version
    GET    /style/rules/stats                    how often each rule's flags were shown,
                                                 approved, edited, and dismissed
    POST   /drafts/{id}/style                    start a check, or resume the draft's last one
                                                 if the draft hasn't changed since (unless
                                                 `fresh`); streams it as it fills in (SSE)
    GET    /drafts/{id}/style                    the check as it stands
    POST   /drafts/{id}/style/flags/{flag_id}    approve | dismiss | settle | edit | reopen |
                                                 regenerate
    POST   /drafts/{id}/style/fixes/{fix_id}     undo a mechanical fix, or put it back
    POST   /drafts/{id}/style/rewrite            research summaries: rewrite the sections so
                                                 they accord with each other
    POST   /drafts/{id}/style/apply              write the accepted changes into the draft

The stream's events are `started` (the full check, once the mechanical fixes are made),
`progress` (which reading passes are still out) and `done` (the full check), as `event:` /
`data:` lines like the fact-check stream.
"""

from __future__ import annotations

import asyncio
import json

from fastapi import APIRouter, Depends, HTTPException
from fastapi.responses import StreamingResponse
from pydantic import BaseModel

from ..auth import verify_api_key
from ..read_only import writable
from ..config import get_drafts_repo
from ..repositories import DraftsRepository
from ..schemas import DraftResponse
from ..services import style
from ..services.indexer import index_draft

router = APIRouter(tags=["style"], dependencies=[Depends(verify_api_key)])


class StyleStartRequest(BaseModel):
    plan: str | None = None       # an id from GET /style/plans; empty means the default
    use_model: bool = True        # False: the mechanical fixes and the safety check only
    fresh: bool = False           # True: a new check even if the draft hasn't changed


class StyleDecisionRequest(BaseModel):
    action: str
    text: str | None = None       # the writer's own wording, for "edit"
    complaint: str | None = None  # what was wrong with the suggestion, for "regenerate"


class StyleFixRequest(BaseModel):
    reverted: bool


def _refuse(error: style.StyleError) -> HTTPException:
    return HTTPException(status_code=error.status, detail=error.message)


def _draft_body(drafts: DraftsRepository, draft_id: str) -> str:
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")
    return draft.body or ""


def _sse(event: str, data: dict) -> bytes:
    return f"event: {event}\ndata: {json.dumps(data)}\n\n".encode("utf-8")


@router.get("/style/plans")
async def style_plans() -> dict:
    return await asyncio.to_thread(style.plans)


@router.get("/style/rules/stats")
async def style_rule_stats(publication: str = "the-batch") -> dict:
    try:
        return await asyncio.to_thread(style.rule_stats, publication)
    except style.StyleError as e:
        raise _refuse(e) from e


@router.post("/drafts/{draft_id}/style")
async def start_style_check(
    draft_id: str,
    payload: StyleStartRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> StreamingResponse:
    draft = drafts.get(draft_id)
    if not draft:
        raise HTTPException(status_code=404, detail="Draft not found")
    try:
        # Read against the draft's own publication; a draft without one is refused (400)
        check = await asyncio.to_thread(style.start, draft_id, draft.body or "",
                                        draft.publication, payload.plan,
                                        payload.use_model, payload.fresh)
    except style.StyleError as e:
        raise _refuse(e) from e

    async def events():
        async for event, data in style.follow(check):
            yield _sse(event, data)

    return StreamingResponse(
        events(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@router.get("/drafts/{draft_id}/style")
async def get_style_check(
    draft_id: str, drafts: DraftsRepository = Depends(get_drafts_repo)
) -> dict:
    body = _draft_body(drafts, draft_id)
    try:
        return style.payload(style.get(draft_id), body)
    except style.StyleError as e:
        raise _refuse(e) from e


@router.post("/drafts/{draft_id}/style/flags/{flag_id}")
async def decide_style_flag(
    draft_id: str,
    flag_id: str,
    payload: StyleDecisionRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> dict:
    body = _draft_body(drafts, draft_id)
    try:
        # A new suggestion asks the model, so it runs off the event loop.
        check = await asyncio.to_thread(style.decide, draft_id, flag_id, payload.action,
                                        payload.text, payload.complaint)
    except style.StyleError as e:
        raise _refuse(e) from e
    return style.payload(check, body)


@router.post("/drafts/{draft_id}/style/fixes/{fix_id}")
async def revert_style_fix(
    draft_id: str,
    fix_id: str,
    payload: StyleFixRequest,
    drafts: DraftsRepository = Depends(get_drafts_repo),
) -> dict:
    body = _draft_body(drafts, draft_id)
    try:
        check = style.revert_fix(draft_id, fix_id, payload.reverted)
    except style.StyleError as e:
        raise _refuse(e) from e
    return style.payload(check, body)


@router.post("/drafts/{draft_id}/style/rewrite")
async def rewrite_style_sections(
    draft_id: str, drafts: DraftsRepository = Depends(get_drafts_repo)
) -> dict:
    body = _draft_body(drafts, draft_id)
    try:
        check = style.rewrite_sections(draft_id)
    except style.StyleError as e:
        raise _refuse(e) from e
    return style.payload(check, body)


@router.post("/drafts/{draft_id}/style/apply", dependencies=[writable("draft")])
async def apply_style_check(
    draft_id: str, drafts: DraftsRepository = Depends(get_drafts_repo)
) -> dict:
    """Write the check's accepted changes and fixes into the draft. Answers with the updated
    draft and the changes that could not be written, for the writer to make by hand."""
    body = _draft_body(drafts, draft_id)
    try:
        new_body, left = style.revision(draft_id, body)
    except style.StyleError as e:
        raise _refuse(e) from e
    updated = drafts.update(draft_id, body=new_body, origin="style")
    if not updated:
        raise HTTPException(status_code=404, detail="Draft not found")
    style.mark_applied(draft_id)
    asyncio.create_task(index_draft(updated))
    return {"draft": DraftResponse.from_draft(updated).model_dump(mode="json"),
            "not_applied": left}
