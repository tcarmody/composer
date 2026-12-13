"""
Newsletter briefs from DataPoints: stored on the item at ingest, returned by the
API, synced, and used in place of the summary when a collection is compiled.
"""

import sqlite3

from dpcommon.ingest import INGEST_ITEMS_PATH, load_fixtures

from backend.config import state
from backend.database import Database
from backend.services.compile import preferred_brief
from backend.services.sync import ENTITY_COLUMNS

FULL = load_fixtures()["datapoints_full"]


def _ingest(client, **changes) -> str:
    return client.post(INGEST_ITEMS_PATH, json={**FULL, **changes}).json()["id"]


def _compile(client, item_id: str) -> str:
    cid = client.post("/collections", json={"name": "Issue 300"}).json()["id"]
    client.post(f"/collections/{cid}/members", json={"member_type": "item", "member_id": item_id})
    return client.post(f"/collections/{cid}/compile", json={}).json()["body"]


def test_ingest_stores_the_briefs_and_the_api_returns_them(client):
    item_id = _ingest(client)
    assert state.items.get(item_id).briefs == FULL["briefs"]
    assert client.get(f"/items/{item_id}").json()["briefs"] == FULL["briefs"]


def test_promoting_again_replaces_the_briefs(client):
    item_id = _ingest(client)
    newer = [{"length": "short", "tone": "neutral", "content": "Rewritten."}]
    assert _ingest(client, briefs=newer) == item_id
    assert state.items.get(item_id).briefs == newer


def test_an_item_without_briefs_has_none(client):
    item_id = _ingest(client, briefs=[])
    assert state.items.get(item_id).briefs == []


def test_compile_uses_the_brief_instead_of_the_summary(client):
    body = _compile(client, _ingest(client))
    assert FULL["briefs"][0]["content"] in body          # the short, neutral one
    assert FULL["summary"] not in body
    assert FULL["briefs"][1]["content"] not in body


def test_compile_falls_back_to_the_summary_without_a_brief(client):
    body = _compile(client, _ingest(client, briefs=[]))
    assert FULL["summary"] in body


def test_preferred_brief_order():
    def b(length, tone, content=None):
        return {"length": length, "tone": tone, "content": content or f"{length}/{tone}"}

    assert preferred_brief([]) is None
    assert preferred_brief([b("sentence", "neutral"), b("short", "neutral")]) == "short/neutral"
    assert preferred_brief([b("short", "opinionated"), b("paragraph", "neutral")]) == "paragraph/neutral"
    assert preferred_brief([b("sentence", "analytical"), b("short", "wry")]) == "short/wry"
    # A length added later still counts, last
    assert preferred_brief([b("headline", "neutral")]) == "headline/neutral"
    # A blank brief is skipped
    assert preferred_brief([b("short", "neutral", "  "), b("sentence", "neutral")]) == "sentence/neutral"


def test_briefs_sync_with_the_item():
    assert "briefs" in ENTITY_COLUMNS["item"]


def test_an_older_database_gains_the_briefs_column(tmp_path):
    path = tmp_path / "old.db"
    conn = sqlite3.connect(path)
    conn.execute(
        """CREATE TABLE items (
            id TEXT PRIMARY KEY, source TEXT NOT NULL, source_ref TEXT, url TEXT,
            title TEXT NOT NULL, author TEXT, published_at TEXT,
            promoted_at TEXT NOT NULL DEFAULT (datetime('now')), content TEXT,
            summary TEXT, key_points TEXT, keywords TEXT, related_links TEXT,
            metadata TEXT, archived_at TEXT)"""
    )
    conn.execute("INSERT INTO items (id, source, title) VALUES ('old-1', 'datapoints', 'Old')")
    conn.commit()
    conn.close()

    from backend.repositories.items import ItemRepository

    item = ItemRepository(Database(path, track_sync=False)).get("old-1")
    assert item.title == "Old"
    assert item.briefs == []
