"""
Exa for the fact-check's web side: with a key, each claim is searched on Exa and Claude
judges it against the pages found, citing them, with no web_search. Without a key, or if
Exa fails or finds nothing, the claim goes to web_search as before.
"""

import json

import httpx
import pytest

from backend.services import exa_search, factcheck, llm, secret_store
from backend.services.exa_search import ExaError, WebPage

from .test_factcheck_library import (
    LIBRARY, PASSAGE, RoutingProvider, cite, everything, reply, text, verdicts,
)

PAGES = [
    WebPage(title="SQLite release history", url="https://sqlite.org/changes.html",
            text="2010-07-21 (3.7.0): Added support for write-ahead logging (WAL)."),
    WebPage(title="Some blog", url="https://blog.example.com/wal", text="WAL is neat."),
]


class ExaAwareProvider(RoutingProvider):
    """Also answers the call that judges a claim against Exa's pages."""

    def __init__(self, claims, pages_answer=None, **kw):
        super().__init__(claims, **kw)
        self.pages_answer = pages_answer
        self.page_calls = []

    async def create_message_async(self, **kwargs):
        if kwargs.get("system") == factcheck.EXA_SYSTEM:
            self.page_calls.append(kwargs)
            return self.pages_answer
        return await super().create_message_async(**kwargs)


@pytest.fixture
def use(monkeypatch):
    def install(provider):
        monkeypatch.setattr(llm, "get_provider", lambda: provider)
        return provider
    return install


SUPPORTED_BY_PAGES = reply(
    text("VERDICT: supported\nCORRECTION: none\n"),
    text("The release history dates WAL to July 2010.",
         citations=[cite(0, "2010-07-21 (3.7.0): Added support for write-ahead logging (WAL).")]),
)


async def run(search_web, find_evidence=None):
    return [e async for e in factcheck.factcheck_events(
        draft_body=PASSAGE, selection=None, find_evidence=find_evidence, search_web=search_web)]


async def found(_claim):
    return PAGES


async def test_with_exa_the_verdict_comes_from_its_pages_without_web_search(use):
    p = use(ExaAwareProvider(["SQLite added WAL mode in 2010"], pages_answer=SUPPORTED_BY_PAGES))
    v = verdicts(await run(found))["c0"]
    assert v.verdict == "supported"
    assert "July 2010" in v.explanation
    assert [(s.url, s.kind, s.item_id) for s in v.sources] == [
        ("https://sqlite.org/changes.html", "web", None)]
    assert v.sources[0].snippet.startswith("2010-07-21")
    assert p.of("web") == []
    # The pages went in as citable documents, and no tools
    call = p.page_calls[0]
    docs = [b for b in call["messages"][0]["content"] if b.get("type") == "document"]
    assert [d["title"] for d in docs] == ["SQLite release history", "Some blog"]
    assert all(d["citations"] == {"enabled": True} for d in docs)
    assert not call.get("tools")


async def test_a_verdict_the_pages_cant_point_to_is_unverified(use):
    use(ExaAwareProvider(["SQLite added WAL mode in 2010"],
                         pages_answer=reply(text("VERDICT: supported\nCORRECTION: none\nTrust me."))))
    assert verdicts(await run(found))["c0"].verdict == "unverified"


async def test_a_contradiction_keeps_its_correction(use):
    answer = reply(
        text("VERDICT: contradicted\nCORRECTION: SQLite added WAL mode in 2010, in version 3.7.0.\n"),
        text("It was 3.7.0.", citations=[cite(0, "3.7.0")]),
    )
    use(ExaAwareProvider(["SQLite added WAL mode in 2010"], pages_answer=answer))
    v = verdicts(await run(found))["c0"]
    assert v.verdict == "contradicted"
    assert v.suggested_correction == "SQLite added WAL mode in 2010, in version 3.7.0."


async def test_if_exa_fails_the_claim_goes_to_web_search(use):
    p = use(ExaAwareProvider(["SQLite added WAL mode in 2010"]))

    async def broken(_claim):
        raise ExaError("Exa search failed: 401")

    v = verdicts(await run(broken))["c0"]
    assert v.verdict == "supported" and v.sources[0].url == "https://sqlite.org/changes.html"
    assert len(p.of("web")) == 1 and p.page_calls == []


async def test_if_exa_finds_nothing_the_claim_goes_to_web_search(use):
    p = use(ExaAwareProvider(["SQLite added WAL mode in 2010"]))

    async def nothing(_claim):
        return []

    assert verdicts(await run(nothing))["c0"].verdict == "supported"
    assert len(p.of("web")) == 1 and p.page_calls == []


async def test_without_exa_it_is_web_search(use):
    p = use(ExaAwareProvider(["SQLite added WAL mode in 2010"]))
    assert verdicts(await run(None))["c0"].verdict == "supported"
    assert len(p.of("web")) == 1 and p.page_calls == []


async def test_the_library_still_rides_along_with_an_exa_verdict(use):
    library_answer = reply(
        text("VERDICT: supported\nCORRECTION: none\n"),
        text("Your notes date it to 2010.", citations=[cite(0, "released July 21, 2010")]),
    )
    use(ExaAwareProvider(["SQLite added WAL mode in 2010"], pages_answer=SUPPORTED_BY_PAGES,
                         library={"SQLite added WAL mode in 2010": library_answer}))
    v = verdicts(await run(found, find_evidence=everything))["c0"]
    assert v.sources[0].kind == "web"
    assert v.library is not None and v.library.sources[0].item_id == "item-wal"


# -- the Exa client ----------------------------------------------------------------------


def exa_replying(status=200, payload=None, seen=None):
    def handle(request: httpx.Request) -> httpx.Response:
        if seen is not None:
            seen.append(request)
        return httpx.Response(status, json=payload if payload is not None else {})
    return httpx.MockTransport(handle)


async def test_search_sends_the_query_and_key_and_reads_the_pages():
    seen = []
    payload = {"results": [
        {"title": "Release history", "url": "https://sqlite.org/changes.html",
         "publishedDate": "2010-07-21", "text": "3.7.0 added WAL."},
        {"title": "No text", "url": "https://example.com/empty", "text": ""},
        {"title": "", "url": "https://example.com/untitled", "text": "Something."},
    ]}
    pages = await exa_search.search("SQLite WAL 2010", api_key="exa-test",
                                    transport=exa_replying(payload=payload, seen=seen))
    assert [(p.title, p.url) for p in pages] == [
        ("Release history", "https://sqlite.org/changes.html"),
        ("https://example.com/untitled", "https://example.com/untitled"),
    ]
    assert pages[0].published == "2010-07-21"
    request = seen[0]
    assert str(request.url) == exa_search.SEARCH_URL
    assert request.headers["x-api-key"] == "exa-test"
    body = json.loads(request.content)
    assert body["query"] == "SQLite WAL 2010"
    assert body["numResults"] == exa_search.NUM_RESULTS
    assert body["contents"]["text"]["maxCharacters"] == exa_search.MAX_CHARACTERS


async def test_a_refused_search_is_an_exa_error():
    with pytest.raises(ExaError, match="401"):
        await exa_search.search("q", api_key="bad", transport=exa_replying(status=401))


def test_there_is_no_searcher_without_a_key(db, monkeypatch):
    monkeypatch.delenv("EXA_API_KEY", raising=False)
    assert exa_search.searcher() is None
    secret_store.set_value("exa", "exa-test")
    assert exa_search.searcher() is not None


def test_the_route_hands_the_fact_check_exa_when_a_key_is_set(client, monkeypatch):
    monkeypatch.delenv("EXA_API_KEY", raising=False)
    captured = []

    async def fake_stream(*, draft_body, selection, find_evidence, search_web=None, on_done=None):
        captured.append(search_web)
        yield b""

    monkeypatch.setattr("backend.routes.drafts.stream_factcheck_sse", fake_stream)
    draft_id = client.post("/drafts", json={"title": "T", "body": PASSAGE}).json()["id"]
    client.post(f"/drafts/{draft_id}/factcheck", json={})
    client.put("/v1/settings/llm-keys", json={"exa": "exa-test"})
    client.post(f"/drafts/{draft_id}/factcheck", json={})
    assert captured[0] is None and captured[1] is not None
