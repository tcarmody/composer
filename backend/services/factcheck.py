"""
Streaming, per-claim fact-check.

Two-stage pipeline:

  1. **Extract** — one fast Haiku 5.5 call. Pulls verbatim verifiable claims
     from the passage. No tools. Returns IDs + offsets.
  2. **Verify** — one Sonnet 5.5 + web_search call per claim, in parallel
     (capped by a semaphore). Each call returns a verdict, explanation, suggested
     correction, and source citations.

Emits as a stream of typed events; a thin SSE adapter lives in the route.

  extracted  → fired once with the full claim list (with offsets in the
               passage) so the UI can render placeholders immediately
  verdict    → fired per claim as its verification completes
  done       → fired once at the end with the model used
  error      → fired on extraction failure, or per-claim on verify failure
"""

from __future__ import annotations

import asyncio
import json
from dataclasses import dataclass, field
from typing import AsyncIterator, Literal

from dpcommon.llm import AnthropicProvider

from ..config import config
from . import llm

EXTRACT_MODEL = llm.FAST_MODEL
VERIFY_MODEL = llm.STANDARD_MODEL
# The current web search tool: dynamic filtering of results, for Sonnet 5.5
WEB_SEARCH_TOOL = "web_search_20260209"
# A server tool that hits its iteration limit mid-turn stops with
# stop_reason "pause_turn"; the turn is resumed by sending it back.
MAX_PAUSE_CONTINUATIONS = 2
EXTRACT_MAX_TOKENS = 1024
VERIFY_MAX_TOKENS = 2048
# web_search_20260209 runs its searches from code Claude writes, so a crashed
# or timed-out script costs a search too; 4 was often used up by those
VERIFY_MAX_SEARCHES = 8
VERIFY_CONCURRENCY = 3
EXTRACT_TIMEOUT = 60.0
VERIFY_TIMEOUT = 180.0
MAX_CLAIMS = 8

Verdict = Literal["supported", "contradicted", "unverified", "needs_context"]
_VALID_VERDICTS: set[str] = {
    "supported",
    "contradicted",
    "unverified",
    "needs_context",
}


EXTRACT_SYSTEM = """You extract verifiable factual claims from a passage so a fact-checker can verify them one by one.

Pick the most consequential claims worth checking: names, dates, numbers, quotes, events, attributions, causal claims. Skip opinions, rhetorical framings, and general background a careful reader would already know.

For each claim, return the EXACT verbatim substring from the passage so it can be located by string match. Do not paraphrase. Do not merge two claims into one quote. Do not split mid-sentence unless the claim itself is mid-sentence.

Cap output at 8 claims. Order by importance.

Respond with JSON only — no fences, no commentary:
{
  "claims": [
    {"claim": "<verbatim substring>", "kind": "stat|date|name|quote|event|attribution|cause"}
  ]
}"""


VERIFY_SYSTEM = """You are a careful fact-checker. You will be given ONE claim from a writer's draft and the passage it came from for context. Use the web_search tool to verify the claim against primary or reputable secondary sources.

When you call web_search from code, it returns the results as a JSON string, not a list: parse it with json.loads before indexing. If a search errors or times out, retry it once with a simpler query rather than giving up.

Be conservative: prefer "unverified" over a confident verdict you cannot ground in the search results. If you find that the claim is wrong, suggest a corrected version that the writer could paste in.

Respond with JSON only — no fences, no commentary:
{
  "verdict": "supported" | "contradicted" | "unverified" | "needs_context",
  "explanation": "<one or two sentences citing what you found>",
  "suggested_correction": "<rewrite of the claim if contradicted, else null>",
  "sources": [
    {"title": "<source title>", "url": "<source url>", "snippet": "<short supporting quote>"}
  ]
}

Rules:
- "supported": the claim is well-supported by the sources.
- "contradicted": the sources clearly disagree with the claim — provide a correction.
- "unverified": you could not find sources strong enough to judge.
- "needs_context": the claim is technically true but misleading without context — explain.
- Always include at least one source unless verdict is "unverified" with no useful results."""


class FactCheckError(Exception):
    """Raised when fact-check cannot be produced."""


@dataclass
class FactCheckSource:
    title: str
    url: str
    snippet: str | None = None


@dataclass
class FactCheckClaim:
    id: str
    claim: str
    kind: str | None = None
    offset: int | None = None
    length: int | None = None
    verdict: Verdict | None = None
    explanation: str = ""
    suggested_correction: str | None = None
    sources: list[FactCheckSource] = field(default_factory=list)


@dataclass
class ExtractedEvent:
    claims: list[FactCheckClaim]


@dataclass
class VerdictEvent:
    claim_id: str
    verdict: Verdict
    explanation: str
    suggested_correction: str | None
    sources: list[FactCheckSource]


@dataclass
class DoneEvent:
    model_used: str


@dataclass
class ErrorEvent:
    message: str
    claim_id: str | None = None


FactCheckEvent = ExtractedEvent | VerdictEvent | DoneEvent | ErrorEvent


async def factcheck_events(
    *,
    draft_body: str,
    selection: str | None,
) -> AsyncIterator[FactCheckEvent]:
    """Async generator of fact-check events. Suitable for SSE adaptation."""
    provider = llm.get_provider()
    if provider is None:
        yield ErrorEvent(
            message=(
                "Anthropic API key is not configured. "
                "Set it in Settings → LLM Keys."
            )
        )
        return

    body = (draft_body or "").strip()
    sel = (selection or "").strip()
    passage = sel or body
    if not passage:
        yield ErrorEvent(message="Nothing to fact-check — passage is empty.")
        return

    # Stage 1: extraction
    try:
        raw_claims = await _extract_claims(passage, body, provider)
    except FactCheckError as e:
        yield ErrorEvent(message=str(e))
        return

    claims: list[FactCheckClaim] = []
    after = 0
    for i, c in enumerate(raw_claims[:MAX_CLAIMS]):
        if not isinstance(c, dict):
            continue
        text = _as_str(c.get("claim"))
        if not text:
            continue
        offset, length = _locate(text, passage, after)
        if offset is not None:
            after = offset + length
        claims.append(
            FactCheckClaim(
                id=f"c{i}",
                claim=text,
                kind=_as_str(c.get("kind")) or None,
                offset=offset,
                length=length,
            )
        )

    yield ExtractedEvent(claims=claims)
    if not claims:
        yield DoneEvent(model_used=VERIFY_MODEL)
        return

    # Stage 2: parallel verification, results emitted as they finish
    queue: asyncio.Queue[FactCheckEvent] = asyncio.Queue()
    sem = asyncio.Semaphore(VERIFY_CONCURRENCY)

    async def worker(claim: FactCheckClaim) -> None:
        # Catch every exception, not just FactCheckError. If a worker dies
        # without queueing an event, the main loop hangs forever waiting on
        # queue.get(). This is the safety net.
        try:
            async with sem:
                event: FactCheckEvent = await _verify_claim(
                    claim, passage, body, provider
                )
        except BaseException as e:  # noqa: BLE001
            event = ErrorEvent(message=str(e) or repr(e), claim_id=claim.id)
        await queue.put(event)

    tasks = [asyncio.create_task(worker(c)) for c in claims]
    pending = len(tasks)
    try:
        while pending > 0:
            event = await queue.get()
            yield event
            pending -= 1
    finally:
        for t in tasks:
            if not t.done():
                t.cancel()
        yield DoneEvent(model_used=VERIFY_MODEL)


# ─── stage 1: claim extraction ──────────────────────────


async def _extract_claims(
    passage: str,
    full_body: str,
    provider: AnthropicProvider,
) -> list[dict]:
    user_parts: list[str] = []
    if passage != full_body and full_body:
        user_parts.append("Full draft (for context only):\n\n" + full_body)
        user_parts.append("Passage to extract claims from:\n\n" + passage)
    else:
        user_parts.append("Passage:\n\n" + passage)

    text = await _ask(
        provider,
        model=config.LLM_MODEL or EXTRACT_MODEL,
        max_tokens=EXTRACT_MAX_TOKENS,
        system=EXTRACT_SYSTEM,
        messages=[{"role": "user", "content": "\n\n".join(user_parts)}],
        timeout=EXTRACT_TIMEOUT,
    )
    parsed = _parse_json(text)
    claims = parsed.get("claims") if isinstance(parsed, dict) else None
    if not isinstance(claims, list):
        raise FactCheckError("Extraction response missing 'claims' array.")
    return claims


# ─── stage 2: per-claim verification ────────────────────


async def _verify_claim(
    claim: FactCheckClaim,
    passage: str,
    full_body: str,
    provider: AnthropicProvider,
) -> VerdictEvent:
    user_parts = [f"Claim to verify:\n\n{claim.claim}"]
    if passage and passage != claim.claim:
        user_parts.append(f"Surrounding passage (context only):\n\n{passage}")
    if full_body and full_body != passage:
        user_parts.append(f"Full draft (additional context):\n\n{full_body}")

    text = await _ask(
        provider,
        model=VERIFY_MODEL,
        max_tokens=VERIFY_MAX_TOKENS,
        system=VERIFY_SYSTEM,
        tools=[
            {
                "type": WEB_SEARCH_TOOL,
                "name": "web_search",
                "max_uses": VERIFY_MAX_SEARCHES,
            }
        ],
        messages=[{"role": "user", "content": "\n\n".join(user_parts)}],
        timeout=VERIFY_TIMEOUT,
    )
    raw = _parse_json(text)
    if not isinstance(raw, dict):
        raise FactCheckError("Verification response was not a JSON object.")

    verdict_raw = _as_str(raw.get("verdict")) or "unverified"
    verdict: Verdict = (
        verdict_raw if verdict_raw in _VALID_VERDICTS else "unverified"  # type: ignore[assignment]
    )
    explanation = _as_str(raw.get("explanation"))
    correction = _as_str(raw.get("suggested_correction")) or None

    sources: list[FactCheckSource] = []
    sources_raw = raw.get("sources")
    if isinstance(sources_raw, list):
        for s in sources_raw:
            if not isinstance(s, dict):
                continue
            url = _as_str(s.get("url"))
            if not url:
                continue
            sources.append(
                FactCheckSource(
                    title=_as_str(s.get("title")) or url,
                    url=url,
                    snippet=_as_str(s.get("snippet")) or None,
                )
            )

    return VerdictEvent(
        claim_id=claim.id,
        verdict=verdict,
        explanation=explanation,
        suggested_correction=correction,
        sources=sources,
    )


def _as_str(value: object) -> str:
    """Coerce a JSON value to a stripped string. Non-strings become ''."""
    if isinstance(value, str):
        return value.strip()
    return ""


# ─── shared helpers ─────────────────────────────────────


async def _ask(
    provider: AnthropicProvider,
    *,
    messages: list[dict],
    timeout: float,
    **request,
) -> str:
    """
    One Messages call, resumed if a server tool pauses the turn, returning the
    answer text. With web_search, Claude narrates between tool turns, so the
    answer is the text after the last tool block; earlier text is commentary.
    Citations can split that answer into several text blocks, so they are
    joined rather than taking only the last one.
    """
    conversation = list(messages)
    try:
        for _ in range(MAX_PAUSE_CONTINUATIONS + 1):
            response = await provider.create_message_async(
                messages=conversation, timeout=timeout, **request
            )
            if response.stop_reason != "pause_turn":
                break
            conversation = [*conversation, {"role": "assistant", "content": response.content}]
    except llm.LLM_ERRORS as e:
        raise FactCheckError(llm.describe_error(e)) from e
    text = _final_text(response.content)
    if not text:
        raise FactCheckError("Anthropic returned no text.")
    return text


def _final_text(content: list) -> str:
    """The text blocks after the last non-text block, joined."""
    tail: list[str] = []
    for block in reversed(content):
        if getattr(block, "type", None) == "text":
            tail.append(block.text)
        elif tail:
            break
    return "".join(reversed(tail)).strip()


def _parse_json(text: str) -> dict | list:
    raw = text.strip()
    if raw.startswith("```"):
        lines = raw.split("\n")
        raw = "\n".join(
            lines[1:-1] if lines and lines[-1].strip() == "```" else lines[1:]
        ).strip()
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        pass
    # Lenient fallback: extract the outermost JSON object or array from prose.
    obj = _extract_outermost(raw, "{", "}")
    arr = _extract_outermost(raw, "[", "]")
    candidate = obj if obj and (not arr or len(obj) > len(arr)) else arr
    if candidate:
        try:
            return json.loads(candidate)
        except json.JSONDecodeError as e:
            raise FactCheckError(
                f"Could not parse response as JSON: {e}"
            ) from e
    raise FactCheckError("Response did not contain a JSON object.")


def _extract_outermost(text: str, open_ch: str, close_ch: str) -> str | None:
    start = text.find(open_ch)
    end = text.rfind(close_ch)
    if start < 0 or end <= start:
        return None
    return text[start : end + 1]


def _locate(claim: str, passage: str, after: int = 0) -> tuple[int | None, int | None]:
    """Where the claim sits in the passage. Claims come back in reading order, so a quote that
    appears more than once is the first occurrence at or after the previous claim's end; only
    if there is none there is it looked for from the top. The app applies a correction at this
    offset, so landing on an earlier occurrence would change the wrong sentence."""
    if not claim:
        return None, None
    idx = passage.find(claim, after)
    if idx < 0:
        idx = passage.find(claim)
    if idx >= 0:
        return idx, len(claim)
    return None, None


# ─── SSE adapter ────────────────────────────────────────


def _sse(event: str, data: dict) -> bytes:
    return f"event: {event}\ndata: {json.dumps(data)}\n\n".encode("utf-8")


async def stream_factcheck_sse(
    *,
    draft_body: str,
    selection: str | None,
) -> AsyncIterator[bytes]:
    """SSE byte stream — adapts factcheck_events for StreamingResponse."""
    async for event in factcheck_events(
        draft_body=draft_body, selection=selection
    ):
        if isinstance(event, ExtractedEvent):
            yield _sse(
                "extracted",
                {
                    "claims": [
                        {
                            "id": c.id,
                            "claim": c.claim,
                            "kind": c.kind,
                            "offset": c.offset,
                            "length": c.length,
                        }
                        for c in event.claims
                    ]
                },
            )
        elif isinstance(event, VerdictEvent):
            yield _sse(
                "verdict",
                {
                    "claim_id": event.claim_id,
                    "verdict": event.verdict,
                    "explanation": event.explanation,
                    "suggested_correction": event.suggested_correction,
                    "sources": [
                        {"title": s.title, "url": s.url, "snippet": s.snippet}
                        for s in event.sources
                    ],
                },
            )
        elif isinstance(event, DoneEvent):
            yield _sse("done", {"model_used": event.model_used})
        elif isinstance(event, ErrorEvent):
            payload: dict = {"message": event.message}
            if event.claim_id:
                payload["claim_id"] = event.claim_id
            yield _sse("error", payload)
