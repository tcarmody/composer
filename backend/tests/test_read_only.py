"""READ_ONLY_ENTITIES: the cloud instance refuses changes to notes, drafts, and collections,
which sync overwrites with the Mac's copies, and says so on /v1/health."""

import pytest
from fastapi.routing import APIRoute

from backend.config import config, state
from backend.services import sync

ALL = frozenset({"note", "draft", "collection"})

# Every route that changes a note, draft, or collection, with the entity it guards
GUARDED = [
    ("POST", "/notes", {"body": "x"}),
    ("PATCH", "/notes/n1", {"body": "x"}),
    ("DELETE", "/notes/n1", None),
    ("POST", "/drafts", {"body": "x"}),
    ("PATCH", "/drafts/d1", {"body": "x"}),
    ("DELETE", "/drafts/d1", None),
    ("POST", "/drafts/d1/append", {"text": "x"}),
    ("POST", "/drafts/d1/google-doc", {}),
    ("POST", "/drafts/d1/revisions/1/restore", None),
    ("POST", "/drafts/d1/sources", {"url": "https://example.com/a"}),
    ("DELETE", "/drafts/d1/sources/1", None),
    ("POST", "/drafts/d1/style/apply", None),
    ("POST", "/collections", {"name": "x"}),
    ("PATCH", "/collections/c1", {"name": "x"}),
    ("DELETE", "/collections/c1", None),
    ("POST", "/collections/c1/members", {"member_type": "item", "member_id": "i1"}),
    ("POST", "/collections/c1/notes", {"body": "x"}),
    ("DELETE", "/collections/c1/members/item/i1", None),
    ("POST", "/collections/c1/reorder", {"members": []}),
    ("POST", "/collections/c1/compile", {}),
]

# Writes under these prefixes that change nothing the writer wrote, so stay open on a
# read-only copy. (A fact-check keeps its result, local check data that never syncs.)
OPEN = {
    ("POST", "/drafts/{draft_id}/assist"),
    ("POST", "/drafts/{draft_id}/factcheck"),
    ("POST", "/drafts/{draft_id}/style"),
    ("POST", "/drafts/{draft_id}/style/flags/{flag_id}"),
    ("POST", "/drafts/{draft_id}/style/fixes/{fix_id}"),
    ("POST", "/drafts/{draft_id}/style/rewrite"),
    ("POST", "/drafts/{draft_id}/readiness"),
    ("POST", "/drafts/{draft_id}/readiness/dismiss"),
}


@pytest.fixture
def read_only(monkeypatch):
    def set_to(entities):
        monkeypatch.setattr(config, "READ_ONLY_ENTITIES", frozenset(entities))
    return set_to


def test_health_reports_nothing_read_only_by_default(client):
    assert client.get("/v1/health").json()["read_only"] == []


def test_health_reports_the_read_only_entities(client, read_only):
    read_only(ALL)
    assert client.get("/v1/health").json()["read_only"] == ["note", "draft", "collection"]


@pytest.mark.parametrize("method,path,body", GUARDED)
def test_every_write_is_refused_with_where_to_edit(client, read_only, method, path, body):
    read_only(ALL)
    r = client.request(method, path, json=body)
    assert r.status_code == 409, r.text
    assert "on your Mac" in r.json()["detail"]


def test_no_write_route_is_left_unguarded():
    from backend.routes import collections, drafts, notes, style

    routes = [r for m in (notes, drafts, collections, style) for r in m.router.routes]
    seen_guarded = 0
    for route in routes:
        if not isinstance(route, APIRoute):
            continue
        if not route.path.startswith(("/notes", "/drafts", "/collections")):
            continue
        guarded = any(
            getattr(d.dependency, "__qualname__", "").startswith("writable")
            for d in route.dependencies
        )
        seen_guarded += guarded
        for method in route.methods - {"GET", "HEAD"}:
            assert guarded or (method, route.path) in OPEN, (
                f"{method} {route.path} changes nothing? Add it to OPEN; else guard it "
                f"with writable(...)"
            )
    assert seen_guarded == len(GUARDED), "GUARDED lists every guarded route"


def test_only_the_named_entities_are_read_only(client, read_only):
    read_only({"draft"})
    assert client.post("/drafts", json={"body": "x"}).status_code == 409
    assert client.post("/notes", json={"body": "x"}).status_code == 201
    assert client.post("/collections", json={"name": "x"}).status_code == 201


def test_reading_still_works(client, read_only):
    draft_id = client.post("/drafts", json={"title": "T", "body": "x"}).json()["id"]
    read_only(ALL)
    assert client.get("/drafts").status_code == 200
    assert client.get(f"/drafts/{draft_id}").json()["body"] == "x"
    assert client.get(f"/drafts/{draft_id}/revisions").status_code == 200
    assert client.get("/notes").status_code == 200
    assert client.get("/collections").status_code == 200


def test_sync_still_writes_a_read_only_copy(client, db, read_only):
    read_only(ALL)
    data = {"id": "cmp-draft-from-mac", "title": "T", "body": "from the Mac", "status": "wip",
            "created_at": "2026-12-13 10:00:00", "updated_at": "2026-12-13 10:00:00"}
    assert sync.apply_entry(db, "draft", data["id"], "upsert", data) == "upserted"
    assert state.drafts.get(data["id"]).body == "from the Mac"
