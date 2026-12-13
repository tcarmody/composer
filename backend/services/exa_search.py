"""
Exa (exa.ai) web search, for the fact-check.

With an Exa key in Settings (or EXA_API_KEY), each claim's web check searches Exa and
gives Claude the top pages' text as citable documents, instead of having Claude run its
own web_search. `searcher()` is None without a key, and the fact-check uses web_search.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Awaitable, Callable

import httpx

from . import secret_store

SEARCH_URL = "https://api.exa.ai/search"
NUM_RESULTS = 5
# Enough of each page to judge a claim, short enough that five fit one call cheaply
MAX_CHARACTERS = 4000
TIMEOUT = 30.0


class ExaError(Exception):
    """The search failed; the fact-check falls back to web_search."""


@dataclass
class WebPage:
    title: str
    url: str
    text: str
    published: str | None = None


# Finds web pages for a claim, most relevant first
WebSearcher = Callable[[str], Awaitable[list[WebPage]]]


async def search(query: str, *, api_key: str, num_results: int = NUM_RESULTS,
                 transport: httpx.AsyncBaseTransport | None = None) -> list[WebPage]:
    """Exa's best pages for `query`, with their text. Pages with no text are left out."""
    body = {
        "query": query,
        "type": "auto",
        "numResults": num_results,
        "contents": {"text": {"maxCharacters": MAX_CHARACTERS}},
    }
    try:
        async with httpx.AsyncClient(timeout=TIMEOUT, transport=transport) as client:
            r = await client.post(SEARCH_URL, json=body, headers={"x-api-key": api_key})
    except httpx.HTTPError as e:
        raise ExaError(f"Exa search failed: {e}") from e
    if r.status_code != 200:
        raise ExaError(f"Exa search failed: {r.status_code} {r.text[:200]}")
    try:
        results = r.json().get("results") or []
    except ValueError as e:
        raise ExaError("Exa returned something other than JSON.") from e

    pages = []
    for res in results:
        if not isinstance(res, dict):
            continue
        url, text = (res.get("url") or "").strip(), (res.get("text") or "").strip()
        if not url or not text:
            continue
        pages.append(WebPage(
            title=(res.get("title") or "").strip() or url,
            url=url,
            text=text,
            published=(res.get("publishedDate") or None),
        ))
    return pages


def searcher() -> WebSearcher | None:
    """A search with the Exa key from Settings, or None if there's no key."""
    key = secret_store.get("exa")
    if not key:
        return None

    async def find(query: str) -> list[WebPage]:
        return await search(query, api_key=key)

    return find
