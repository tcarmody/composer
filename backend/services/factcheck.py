"""
Streaming, per-claim fact-check, library first.

  1. **Extract**: one fast Haiku 5.5 call. Pulls verbatim verifiable claims
     from the passage, most important first. The first MAX_CLAIMS are checked;
     the rest are reported as unchecked rather than dropped silently.
  2. **Library**: for each claim, up to six passages from the writer's own
     library (the draft's linked sources first, then the rest of the library,
     by hybrid search) go to one Sonnet call as documents with citations on,
     so the finding points at exact passages. No tools.
  3. **Web**: every claim gets it: the verdict is the web's, and the
     library's finding rides along with its cited passages whenever the
     library had something to say. The two run at the same time, so the
     library adds no wait. With an Exa key, the claim is searched on Exa and
     the top pages go to one Sonnet call as documents with citations on, like
     the library's; without one, or if Exa fails or finds nothing, it's one
     Sonnet + web_search call, as before.

Claims are checked in parallel (capped by a semaphore). Emits typed events;
a thin SSE adapter lives at the bottom.

  extracted  → once, with the claims to check (offsets in the passage) so the
               UI can render placeholders immediately
  verdict    → per claim as its check completes, with `library` when the
               library bore on it
  done       → once at the end: the model, how many claims the library bore
               on, and the claims past the cap that weren't checked
  error      → on extraction failure, or per claim on a failed check
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
from dataclasses import dataclass, field
from typing import AsyncIterator, Awaitable, Callable, Literal

from dpcommon.llm import AnthropicProvider

from ..config import config
from . import llm
from .exa_search import ExaError, WebPage, WebSearcher

EXTRACT_MODEL = llm.FAST_MODEL
VERIFY_MODEL = llm.STANDARD_MODEL
# The current web search tool: dynamic filtering of results, for Sonnet 5.5
WEB_SEARCH_TOOL = "web_search_20260209"
# A server tool that hits its iteration limit mid-turn stops with
# stop_reason "pause_turn"; the turn is resumed by sending it back.
MAX_PAUSE_CONTINUATIONS = 2
# Room for 20 verbatim claims with headroom: at 1024, a long draft's list was
# cut off mid-object and failed to parse
EXTRACT_MAX_TOKENS = 4096
# The answer follows the model's searches and narration in the same budget
VERIFY_MAX_TOKENS = 8192
# Turning a malformed verification answer into JSON (see _repair_verdict)
REPAIR_MODEL = llm.FAST_MODEL
REPAIR_MAX_TOKENS = 4096
REPAIR_TIMEOUT = 60.0
# web_search_20260209 runs its searches from code Claude writes, so a crashed
# or timed-out script costs a search too; 4 was often used up by those
VERIFY_MAX_SEARCHES = 8
VERIFY_CONCURRENCY = 3
EXTRACT_TIMEOUT = 60.0
VERIFY_TIMEOUT = 180.0
MAX_CLAIMS = 15
# Extraction lists this many at most, so claims past MAX_CLAIMS can be reported
EXTRACT_MAX_CLAIMS = 20
LIBRARY_MAX_PASSAGES = 6
LIBRARY_MAX_TOKENS = 1024
LIBRARY_TIMEOUT = 60.0

logger = logging.getLogger(__name__)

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

List at most 20 claims, the most important first: only the first few may get checked.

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


EXA_SYSTEM = """You are a careful fact-checker. You will be given ONE claim from a writer's draft, the passage it came from, and web pages found by a search for it, as documents. Judge the claim against those pages only, not your own knowledge, preferring primary or reputable secondary sources.

Answer in exactly this shape, with no JSON and no preamble:
VERDICT: supported | contradicted | unverified | needs_context
CORRECTION: <the claim rewritten to match the pages, or none>
<one or two sentences saying what the pages show, citing them>

- supported: a reliable page states the claim.
- contradicted: a reliable page clearly says otherwise. Give a correction.
- needs_context: the pages bear it out, but it misleads as written. Explain.
- unverified: the pages don't settle it. Be conservative: prefer unverified to a verdict you can't ground in the pages."""


LIBRARY_SYSTEM = """You are a careful fact-checker. You will be given ONE claim from a writer's draft, the passage it came from, and passages from the writer's own research library as documents. Judge the claim against those documents only, not your own knowledge.

Answer in exactly this shape, with no JSON and no preamble:
VERDICT: supported | contradicted | unverified | needs_context
CORRECTION: <the claim rewritten to match the documents, or none>
<one or two sentences saying what the documents show, citing them>

- supported: a document states the claim.
- contradicted: a document clearly says otherwise. Give a correction.
- needs_context: the documents bear it out, but it misleads as written. Explain.
- unverified: the documents don't settle it. When in doubt, say unverified: the claim gets a web search either way."""


# Extraction asks for structured output, so the API guarantees JSON of this
# shape: a verbatim quote can't break it with an unescaped quotation mark.
EXTRACT_SCHEMA: dict = {
    "type": "object",
    "properties": {
        "claims": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "claim": {"type": "string"},
                    "kind": {
                        "type": "string",
                        "enum": ["stat", "date", "name", "quote", "event", "attribution", "cause"],
                    },
                },
                "required": ["claim", "kind"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["claims"],
    "additionalProperties": False,
}

# The web_search verification answers in prose-wrapped JSON (structured output
# can't be combined with the search's citations). When that JSON doesn't parse,
# a fast call restates the answer in this shape.
VERIFY_SCHEMA: dict = {
    "type": "object",
    "properties": {
        "verdict": {
            "type": "string",
            "enum": ["supported", "contradicted", "unverified", "needs_context"],
        },
        "explanation": {"type": "string"},
        "suggested_correction": {"anyOf": [{"type": "string"}, {"type": "null"}]},
        "sources": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "title": {"type": "string"},
                    "url": {"type": "string"},
                    "snippet": {"type": "string"},
                },
                "required": ["title", "url", "snippet"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["verdict", "explanation", "suggested_correction", "sources"],
    "additionalProperties": False,
}

REPAIR_SYSTEM = """You turn a fact-checker's answer into JSON. The answer was meant to be JSON but is malformed: for example a quotation mark inside a string isn't escaped, or a comma is missing. Restate it exactly in the required shape. Keep its verdict, explanation, correction, and every source with its URL; do not add, drop, or judge anything."""


def _json_format(schema: dict) -> dict:
    """output_config for structured output matching `schema`."""
    return {"format": {"type": "json_schema", "schema": schema}}


class FactCheckError(Exception):
    """Raised when fact-check cannot be produced."""


SourceKind = Literal["library", "web"]


@dataclass
class FactCheckSource:
    title: str
    url: str
    snippet: str | None = None
    kind: SourceKind = "web"
    # Library sources: the item the cited passage came from
    item_id: str | None = None


@dataclass
class LibraryPassage:
    """A passage of the writer's library offered as evidence for one claim."""

    item_id: str
    title: str
    url: str | None
    text: str


# Finds library passages for a claim, most relevant first
EvidenceFinder = Callable[[str], Awaitable[list[LibraryPassage]]]


@dataclass
class LibraryFinding:
    """What the writer's library says about a claim, shown with the web verdict."""

    verdict: "Verdict"
    explanation: str
    suggested_correction: str | None
    sources: list[FactCheckSource]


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
    # The library's finding, when its passages bore on the claim
    library: LibraryFinding | None = None


@dataclass
class DoneEvent:
    model_used: str
    # Claims the writer's library bore on (supported, contradicted, or qualified)
    found_in_library: int = 0
    # Claims found past MAX_CLAIMS, in order of importance, that weren't checked
    unchecked: list[str] = field(default_factory=list)


@dataclass
class ErrorEvent:
    message: str
    claim_id: str | None = None


FactCheckEvent = ExtractedEvent | VerdictEvent | DoneEvent | ErrorEvent


async def factcheck_events(
    *,
    draft_body: str,
    selection: str | None,
    find_evidence: EvidenceFinder | None = None,
    search_web: WebSearcher | None = None,
) -> AsyncIterator[FactCheckEvent]:
    """Async generator of fact-check events. Suitable for SSE adaptation.
    Without `find_evidence`, every claim goes straight to the web. With
    `search_web` (Exa), the web check reads the pages it finds; without it,
    Claude searches with web_search."""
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

    found = [
            (_as_str(c.get("claim")), _as_str(c.get("kind")) or None)
            for c in raw_claims
            if isinstance(c, dict) and _as_str(c.get("claim"))
        ]
    unchecked = [text for text, _ in found[MAX_CLAIMS:]]
    claims: list[FactCheckClaim] = []
    after = 0
    for i, (text, kind) in enumerate(found[:MAX_CLAIMS]):
        offset, length = _locate(text, passage, after)
        if offset is not None:
            after = offset + length
        claims.append(
            FactCheckClaim(
                id=f"c{i}",
                claim=text,
                kind=kind,
                offset=offset,
                length=length,
            )
        )

    yield ExtractedEvent(claims=claims)
    if not claims:
        yield DoneEvent(model_used=VERIFY_MODEL, unchecked=unchecked)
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
                event: FactCheckEvent = await _check_claim(
                    claim, passage, body, provider, find_evidence, search_web
                )
        except BaseException as e:  # noqa: BLE001
            event = ErrorEvent(message=str(e) or repr(e), claim_id=claim.id)
        await queue.put(event)

    tasks = [asyncio.create_task(worker(c)) for c in claims]
    pending = len(tasks)
    found_in_library = 0
    try:
        while pending > 0:
            event = await queue.get()
            if isinstance(event, VerdictEvent) and event.library is not None:
                found_in_library += 1
            yield event
            pending -= 1
    finally:
        for t in tasks:
            if not t.done():
                t.cancel()
        yield DoneEvent(
            model_used=VERIFY_MODEL,
            found_in_library=found_in_library,
            unchecked=unchecked,
        )


async def _check_claim(
    claim: FactCheckClaim,
    passage: str,
    body: str,
    provider: AnthropicProvider,
    find_evidence: EvidenceFinder | None,
    search_web: WebSearcher | None = None,
) -> VerdictEvent:
    """The library and the web side by side. The web gives the verdict; the
    library's finding is attached when its passages bore on the claim. A failed
    library check is logged and left out; a failed web check fails the claim."""
    library_task = (
        asyncio.create_task(_library_finding(claim, passage, provider, find_evidence))
        if find_evidence is not None else None
    )
    try:
        web = await _web_verdict(claim, passage, body, provider, search_web)
    except BaseException:
        if library_task is not None:
            library_task.cancel()
        raise
    if library_task is not None:
        finding = await library_task
        if finding is not None and finding.verdict != "unverified":
            web.library = finding
    return web


async def _library_finding(
    claim: FactCheckClaim,
    passage: str,
    provider: AnthropicProvider,
    find_evidence: EvidenceFinder,
) -> LibraryFinding | None:
    try:
        evidence = await find_evidence(claim.claim)
        if not evidence:
            return None
        return await _check_in_library(claim, passage, evidence, provider)
    except Exception as e:  # noqa: BLE001  never let the library sink the web verdict
        logger.info("Library check failed for %s: %s", claim.id, e)
        return None


async def _web_verdict(
    claim: FactCheckClaim,
    passage: str,
    body: str,
    provider: AnthropicProvider,
    search_web: WebSearcher | None,
) -> VerdictEvent:
    """Exa's pages when there's a key and it finds some; otherwise web_search."""
    if search_web is not None:
        try:
            pages = await search_web(claim.claim)
        except ExaError as e:
            logger.info("Exa failed for %s, using web_search: %s", claim.id, e)
            pages = []
        if pages:
            return await _check_on_pages(claim, passage, pages, provider)
    return await _verify_claim(claim, passage, body, provider)


async def _check_on_pages(
    claim: FactCheckClaim,
    passage: str,
    pages: list[WebPage],
    provider: AnthropicProvider,
) -> VerdictEvent:
    """One call, Exa's pages as citable documents, no tools."""
    evidence = [
        LibraryPassage(item_id=p.url, title=p.title, url=p.url, text=p.text) for p in pages
    ]
    finding = await _judge_documents(claim, passage, evidence, provider,
                                     system=EXA_SYSTEM, kind="web")
    return VerdictEvent(
        claim_id=claim.id,
        verdict=finding.verdict,
        explanation=finding.explanation,
        suggested_correction=finding.suggested_correction,
        sources=finding.sources,
    )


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
        output_config=_json_format(EXTRACT_SCHEMA),
        messages=[{"role": "user", "content": "\n\n".join(user_parts)}],
        timeout=EXTRACT_TIMEOUT,
    )
    parsed = _parse_json(text)
    claims = parsed.get("claims") if isinstance(parsed, dict) else None
    if not isinstance(claims, list):
        raise FactCheckError("Extraction response missing 'claims' array.")
    return claims


# ─── stage 2: the writer's library ──────────────────────


async def _check_in_library(
    claim: FactCheckClaim,
    passage: str,
    evidence: list[LibraryPassage],
    provider: AnthropicProvider,
) -> LibraryFinding:
    """One call, the passages as citable documents, no tools."""
    return await _judge_documents(claim, passage, evidence, provider,
                                  system=LIBRARY_SYSTEM, kind="library")


async def _judge_documents(
    claim: FactCheckClaim,
    passage: str,
    evidence: list[LibraryPassage],
    provider: AnthropicProvider,
    *,
    system: str,
    kind: SourceKind,
) -> LibraryFinding:
    """Claude judges the claim against `evidence` only, citing it."""
    documents = [
        {
            "type": "document",
            "source": {"type": "text", "media_type": "text/plain", "data": p.text},
            "title": p.title,
            "citations": {"enabled": True},
        }
        for p in evidence
    ]
    prompt = f"Claim to check:\n\n{claim.claim}"
    if passage and passage != claim.claim:
        prompt += f"\n\nThe passage it comes from (context only):\n\n{passage}"
    try:
        response = await provider.create_message_async(
            model=VERIFY_MODEL,
            max_tokens=LIBRARY_MAX_TOKENS,
            system=system,
            messages=[{"role": "user", "content": [*documents, {"type": "text", "text": prompt}]}],
            timeout=LIBRARY_TIMEOUT,
        )
    except llm.LLM_ERRORS as e:
        raise FactCheckError(llm.describe_error(e)) from e
    return _parse_library_answer(response.content, evidence, kind=kind)


_VERDICT_LINE = re.compile(r"^\s*VERDICT:\s*([a-z_]+)", re.IGNORECASE | re.MULTILINE)
_CORRECTION_LINE = re.compile(r"^\s*CORRECTION:\s*(.*)$", re.IGNORECASE | re.MULTILINE)


def _parse_library_answer(
    content: list, evidence: list[LibraryPassage], *, kind: SourceKind = "library"
) -> LibraryFinding:
    """Read the verdict and correction lines, and turn each citation into a
    source (one per item or page, with the first passage cited from it)."""
    text = "".join(getattr(b, "text", "") for b in content if getattr(b, "type", None) == "text")
    match = _VERDICT_LINE.search(text)
    if not match:
        raise FactCheckError(f"{'Library' if kind == 'library' else 'Web'} check gave no verdict.")
    verdict_raw = match.group(1).lower()
    verdict: Verdict = verdict_raw if verdict_raw in _VALID_VERDICTS else "unverified"  # type: ignore[assignment]

    correction_match = _CORRECTION_LINE.search(text)
    correction = (correction_match.group(1).strip() if correction_match else "") or None
    if correction and correction.lower().rstrip(".") in ("none", "null", "n/a"):
        correction = None
    explanation = _CORRECTION_LINE.sub("", _VERDICT_LINE.sub("", text, count=1), count=1).strip()
    explanation = re.sub(r"^\s*\|[^\n]*\n", "", explanation)  # an echoed options line
    explanation = re.sub(r"\s+", " ", explanation).strip()

    sources: list[FactCheckSource] = []
    seen: set[str] = set()
    for block in content:
        for citation in getattr(block, "citations", None) or []:
            index = getattr(citation, "document_index", None)
            if not isinstance(index, int) or not 0 <= index < len(evidence):
                continue
            p = evidence[index]
            if p.item_id in seen:
                continue
            seen.add(p.item_id)
            sources.append(FactCheckSource(
                title=p.title,
                url=p.url or "",
                snippet=(getattr(citation, "cited_text", "") or "").strip() or None,
                kind=kind,
                item_id=p.item_id if kind == "library" else None,
            ))
    # A verdict the documents can't point to isn't one
    if verdict != "unverified" and not sources:
        verdict = "unverified"
    return LibraryFinding(
        verdict=verdict,
        explanation=explanation,
        suggested_correction=correction if verdict == "contradicted" else None,
        sources=sources,
    )


def library_finder(
    *,
    source_item_ids: list[str],
    search: Callable[[str, int], Awaitable[list[LibraryPassage]]],
) -> EvidenceFinder:
    """An EvidenceFinder over the library: search for the claim, then put
    passages from the draft's own sources first, keeping LIBRARY_MAX_PASSAGES."""
    own = set(source_item_ids)

    async def find(claim: str) -> list[LibraryPassage]:
        hits = await search(claim, LIBRARY_MAX_PASSAGES * 4)
        ranked = sorted(enumerate(hits), key=lambda ih: (ih[1].item_id not in own, ih[0]))
        return [p for _, p in ranked][:LIBRARY_MAX_PASSAGES]

    return find


# ─── stage 3: the web ───────────────────────────────────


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
    try:
        raw = _parse_json(text)
    except FactCheckError as e:
        logger.info("Verification for %s wasn't valid JSON (%s); repairing", claim.id, e)
        raw = await _repair_verdict(text, provider)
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
                    kind="web",
                )
            )

    return VerdictEvent(
        claim_id=claim.id,
        verdict=verdict,
        explanation=explanation,
        suggested_correction=correction,
        sources=sources,
    )


async def _repair_verdict(text: str, provider: AnthropicProvider) -> dict:
    """Restate a malformed verification answer as JSON, with structured output."""
    repaired = await _ask(
        provider,
        model=REPAIR_MODEL,
        max_tokens=REPAIR_MAX_TOKENS,
        system=REPAIR_SYSTEM,
        output_config=_json_format(VERIFY_SCHEMA),
        messages=[{"role": "user", "content": f"The answer to restate:\n\n{text}"}],
        timeout=REPAIR_TIMEOUT,
    )
    try:
        raw = json.loads(repaired)
    except json.JSONDecodeError as e:
        raise FactCheckError(f"Could not parse response as JSON: {e}") from e
    if not isinstance(raw, dict):
        raise FactCheckError("Verification response was not a JSON object.")
    return raw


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
    if response.stop_reason == "max_tokens":
        # A cut-off answer is cut-off JSON; say so rather than report a parse error
        raise FactCheckError("Claude ran out of room before finishing its answer. Try a shorter selection.")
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


def _source_json(s: FactCheckSource) -> dict:
    return {"title": s.title, "url": s.url, "snippet": s.snippet, "kind": s.kind, "item_id": s.item_id}


def _event_json(event) -> tuple[str, dict]:
    """An event as its SSE name and payload."""
    if isinstance(event, ExtractedEvent):
        return "extracted", {
            "claims": [
                {"id": c.id, "claim": c.claim, "kind": c.kind, "offset": c.offset, "length": c.length}
                for c in event.claims
            ]
        }
    if isinstance(event, VerdictEvent):
        return "verdict", {
            "claim_id": event.claim_id,
            "verdict": event.verdict,
            "explanation": event.explanation,
            "suggested_correction": event.suggested_correction,
            "sources": [_source_json(s) for s in event.sources],
            "library": None if event.library is None else {
                "verdict": event.library.verdict,
                "explanation": event.library.explanation,
                "suggested_correction": event.library.suggested_correction,
                "sources": [_source_json(s) for s in event.library.sources],
            },
        }
    if isinstance(event, DoneEvent):
        return "done", {
            "model_used": event.model_used,
            "found_in_library": event.found_in_library,
            "unchecked": event.unchecked,
        }
    payload: dict = {"message": event.message}
    if event.claim_id:
        payload["claim_id"] = event.claim_id
    return "error", payload


class RunRecorder:
    """Builds a finished run's result from its events: each claim with its verdict (or
    its error), the claims left unchecked, and how many the library covered. `result` is
    None until the run is done, and stays None for a run that failed outright."""

    def __init__(self) -> None:
        self._claims: dict[str, dict] = {}
        self.result: dict | None = None

    def add(self, name: str, data: dict) -> None:
        if name == "extracted":
            self._claims = {c["id"]: {**c, "status": "pending"} for c in data["claims"]}
        elif name == "verdict" and data["claim_id"] in self._claims:
            fields = {k: v for k, v in data.items() if k != "claim_id"}
            self._claims[data["claim_id"]].update(fields, status="verified")
        elif name == "error" and data.get("claim_id") in self._claims:
            self._claims[data["claim_id"]].update(status="failed", error=data["message"])
        elif name == "done":
            self.result = {
                "claims": list(self._claims.values()),
                "unchecked": data["unchecked"],
                "found_in_library": data["found_in_library"],
                "model_used": data["model_used"],
            }


async def stream_factcheck_sse(
    *,
    draft_body: str,
    selection: str | None,
    find_evidence: EvidenceFinder | None = None,
    search_web: WebSearcher | None = None,
    on_done: Callable[[dict], None] | None = None,
) -> AsyncIterator[bytes]:
    """SSE byte stream — adapts factcheck_events for StreamingResponse. `on_done` gets the
    finished run's result (see RunRecorder) before the done event goes out."""
    recorder = RunRecorder()
    async for event in factcheck_events(
        draft_body=draft_body, selection=selection, find_evidence=find_evidence,
        search_web=search_web,
    ):
        name, data = _event_json(event)
        recorder.add(name, data)
        if name == "done" and on_done is not None and recorder.result is not None:
            on_done(recorder.result)
        yield _sse(name, data)
