"""
Library-first fact-checking: each claim is checked against the writer's own
library (documents with citations, no tools) alongside the usual web search.
The web gives the verdict; the library's finding rides along with its cited
passages. Claims past the cap are reported, not dropped.
"""

import json
from types import SimpleNamespace

import pytest

from backend.services import factcheck, llm
from backend.services.factcheck import LibraryPassage, library_finder

PASSAGE = "SQLite added WAL mode in 2010. It costs nothing."

LIBRARY = [
    LibraryPassage(item_id="item-wal", title="SQLite: Write-Ahead Logging", url="https://sqlite.org/wal.html",
                   text="WAL mode arrived in SQLite 3.7.0, released July 21, 2010."),
    LibraryPassage(item_id="item-license", title="SQLite licensing", url=None,
                   text="SQLite is in the public domain and free for any use."),
]


def text(t, citations=None):
    return SimpleNamespace(type="text", text=t, citations=citations)


def cite(index, cited):
    return SimpleNamespace(type="char_location", document_index=index, cited_text=cited)


def reply(*blocks):
    return SimpleNamespace(stop_reason="end_turn", content=list(blocks))


WEB_SUPPORTED = reply(text(json.dumps({
    "verdict": "supported", "explanation": "Release notes say July 2010.",
    "sources": [{"title": "Release history", "url": "https://sqlite.org/changes.html"}],
})))


class RoutingProvider:
    """Answers each request by what it is: extraction (no tools, no documents),
    library (documents), or web (the web_search tool)."""

    def __init__(self, claims, library=None, web=None):
        self.extract = reply(text(json.dumps({"claims": [{"claim": c} for c in claims]})))
        self.library = library or {}
        self.web = web or {}
        self.calls = []

    async def create_message_async(self, **kwargs):
        content = kwargs["messages"][0]["content"]
        if kwargs.get("tools"):
            kind = "web"
        elif isinstance(content, list) and any(b.get("type") == "document" for b in content):
            kind = "library"
        else:
            kind = "extract"
        self.calls.append((kind, kwargs))
        if kind == "extract":
            return self.extract
        prompt = content[-1]["text"] if kind == "library" else content
        for claim, answer in getattr(self, kind).items():
            if claim in prompt:
                if isinstance(answer, BaseException):
                    raise answer
                return answer
        return WEB_SUPPORTED if kind == "web" else reply(text("VERDICT: unverified\nCORRECTION: none\nNothing here."))

    def of(self, kind):
        return [kw for k, kw in self.calls if k == kind]


@pytest.fixture
def use(monkeypatch):
    def install(provider):
        monkeypatch.setattr(llm, "get_provider", lambda: provider)
        return provider
    return install


async def run(find_evidence=None):
    return [e async for e in factcheck.factcheck_events(
        draft_body=PASSAGE, selection=None, find_evidence=find_evidence)]


async def everything(_claim):
    return LIBRARY


def verdicts(events):
    return {e.claim_id: e for e in events if isinstance(e, factcheck.VerdictEvent)}


# ---------------------------------------------------------------------------


async def test_library_support_rides_along_with_the_web_verdict(use):
    provider = use(RoutingProvider(
        ["SQLite added WAL mode in 2010"],
        library={"SQLite added WAL mode in 2010": reply(
            text("VERDICT: supported\nCORRECTION: none\n"),
            text("SQLite 3.7.0 shipped WAL in July 2010.", [cite(0, "WAL mode arrived in SQLite 3.7.0, released July 21, 2010.")]),
        )},
    ))
    events = await run(everything)
    v = verdicts(events)["c0"]
    assert v.verdict == "supported"  # the web's
    assert [s.kind for s in v.sources] == ["web"]
    assert v.library.verdict == "supported"
    assert v.library.explanation == "SQLite 3.7.0 shipped WAL in July 2010."
    (src,) = v.library.sources
    assert (src.kind, src.item_id, src.title) == ("library", "item-wal", "SQLite: Write-Ahead Logging")
    assert src.snippet.startswith("WAL mode arrived")
    # Every claim still gets the web search
    assert len(provider.of("web")) == 1
    assert events[-1].found_in_library == 1


async def test_library_request_sends_documents_with_citations_and_no_tools(use):
    provider = use(RoutingProvider(["SQLite added WAL mode in 2010"]))
    await run(everything)
    (req,) = provider.of("library")
    docs = [b for b in req["messages"][0]["content"] if b["type"] == "document"]
    assert [d["title"] for d in docs] == [p.title for p in LIBRARY]
    assert all(d["citations"] == {"enabled": True} for d in docs)
    assert docs[0]["source"] == {"type": "text", "media_type": "text/plain", "data": LIBRARY[0].text}
    assert "tools" not in req
    assert req["model"] == factcheck.VERIFY_MODEL


async def test_a_contradiction_in_the_library_comes_with_its_correction(use):
    use(RoutingProvider(
        ["SQLite added WAL mode in 2010"],
        library={"SQLite added WAL mode in 2010": reply(
            text("VERDICT: contradicted\nCORRECTION: SQLite added WAL mode in 2011\n"),
            text("Your source says 2011.", [cite(1, "public domain")]),
        )},
    ))
    v = verdicts(await run(everything))["c0"]
    assert v.verdict == "supported"
    assert v.library.verdict == "contradicted"
    assert v.library.suggested_correction == "SQLite added WAL mode in 2011"


async def test_an_unverified_or_uncited_library_finding_is_left_out(use):
    use(RoutingProvider(
        ["SQLite added WAL mode in 2010", "It costs nothing"],
        library={
            "SQLite added WAL mode in 2010": reply(text("VERDICT: unverified\nCORRECTION: none\nNot covered.")),
            # Claims support but cites nothing: not a library finding
            "It costs nothing": reply(text("VERDICT: supported\nCORRECTION: none\nIt's free.")),
        },
    ))
    events = await run(everything)
    assert all(v.library is None for v in verdicts(events).values())
    assert events[-1].found_in_library == 0


async def test_no_passages_means_no_library_call(use):
    provider = use(RoutingProvider(["SQLite added WAL mode in 2010"]))

    async def nothing(_claim):
        return []

    await run(nothing)
    assert provider.of("library") == []
    assert len(provider.of("web")) == 1


async def test_a_failed_library_check_leaves_the_web_verdict(use):
    use(RoutingProvider(
        ["SQLite added WAL mode in 2010"],
        library={"SQLite added WAL mode in 2010": factcheck.FactCheckError("boom")},
    ))
    v = verdicts(await run(everything))["c0"]
    assert v.verdict == "supported" and v.library is None


async def test_a_failed_finder_leaves_the_web_verdict(use):
    use(RoutingProvider(["SQLite added WAL mode in 2010"]))

    async def broken(_claim):
        raise RuntimeError("index unavailable")

    v = verdicts(await run(broken))["c0"]
    assert v.verdict == "supported" and v.library is None


async def test_without_a_finder_only_the_web_is_asked(use):
    provider = use(RoutingProvider(["SQLite added WAL mode in 2010"]))
    await run(None)
    assert [k for k, _ in provider.calls] == ["extract", "web"]


async def test_claims_past_the_cap_are_reported_unchecked(use):
    claims = [f"Claim number {i}" for i in range(factcheck.MAX_CLAIMS + 3)]
    provider = use(RoutingProvider(claims))
    events = await run(None)
    assert len(events[0].claims) == factcheck.MAX_CLAIMS
    assert events[-1].unchecked == claims[factcheck.MAX_CLAIMS:]
    assert len(provider.of("web")) == factcheck.MAX_CLAIMS
    assert "at most 20" in factcheck.EXTRACT_SYSTEM


async def test_finder_puts_the_drafts_own_sources_first():
    hits = [LibraryPassage(item_id=f"i{n}", title=f"T{n}", url=None, text="x") for n in range(30)]
    seen = {}

    async def search(claim, limit):
        seen["limit"] = limit
        return hits

    find = library_finder(source_item_ids=["i9", "i3"], search=search)
    found = await find("claim")
    assert [p.item_id for p in found] == ["i3", "i9", "i0", "i1", "i2", "i4"]
    assert seen["limit"] == factcheck.LIBRARY_MAX_PASSAGES * 4


async def test_sse_carries_sources_kinds_library_and_the_done_counts(use):
    use(RoutingProvider(
        ["SQLite added WAL mode in 2010"],
        library={"SQLite added WAL mode in 2010": reply(
            text("VERDICT: supported\nCORRECTION: none\n"),
            text("3.7.0, 2010.", [cite(0, "released July 21, 2010")]),
        )},
    ))
    chunks = [c.decode() async for c in factcheck.stream_factcheck_sse(
        draft_body=PASSAGE, selection=None, find_evidence=everything)]
    events = {c.split("\n")[0][7:]: json.loads(c.split("\n")[1][6:]) for c in chunks}
    v = events["verdict"]
    assert v["sources"][0] == {"title": "Release history", "url": "https://sqlite.org/changes.html",
                               "snippet": None, "kind": "web", "item_id": None}
    assert v["library"]["verdict"] == "supported"
    assert v["library"]["sources"][0]["item_id"] == "item-wal"
    assert events["done"]["found_in_library"] == 1
    assert events["done"]["unchecked"] == []


def test_the_route_searches_items_and_passes_the_finder(client, monkeypatch):
    captured = {}

    async def fake_stream(*, draft_body, selection, find_evidence, search_web=None, on_done=None):
        captured["finder"] = find_evidence
        yield b"event: done\ndata: {}\n\n"

    monkeypatch.setattr("backend.routes.drafts.stream_factcheck_sse", fake_stream)
    draft = client.post("/drafts", json={"title": "T", "body": PASSAGE}).json()
    r = client.post(f"/drafts/{draft['id']}/factcheck", json={})
    assert r.status_code == 200
    assert captured["finder"] is not None


async def test_the_routes_finder_returns_library_passages_own_sources_first(client, monkeypatch):
    """The finder the route builds, against a real library (BM25 only; no Voyage key)."""
    from backend.config import state

    def add_item(title, text):
        item, _ = state.items.create(
            source="test", source_ref=title, url=f"https://example.test/{len(title)}", title=title,
            author=None, published_at=None, content=text, summary=None, key_points=None,
            keywords=None, related_links=None, metadata=None,
        )
        state.chunks.replace_for_source(source_type="item", source_id=item.id, chunks=[(text, None, None)])
        return item

    other = add_item("WAL explained", "SQLite added WAL mode in 2010 with version 3.7.0.")
    own = add_item("SQLite history", "SQLite added WAL mode in 3.7.0, in 2010.")
    add_item("Unrelated", "Bread rises when yeast ferments sugar.")

    draft = client.post("/drafts", json={"title": "T", "body": PASSAGE}).json()
    state.drafts.append_body(draft["id"], text="More.", item_id=own.id, excerpt="3.7.0")

    captured = {}

    async def fake_stream(*, draft_body, selection, find_evidence, search_web=None, on_done=None):
        captured["finder"] = find_evidence
        yield b""

    monkeypatch.setattr("backend.routes.drafts.stream_factcheck_sse", fake_stream)
    client.post(f"/drafts/{draft['id']}/factcheck", json={})

    found = await captured["finder"]("SQLite added WAL mode in 2010")
    assert [p.item_id for p in found][:2] == [own.id, other.id]
    assert found[0].title == "SQLite history"
    assert "Bread" not in " ".join(p.text for p in found)
