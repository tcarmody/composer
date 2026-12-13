"""Draft version history: every change to a body keeps the version before it, labeled with
what made the change, and any version can be put back."""

import sqlite3

from backend.config import state
from backend.database import SCHEMA_VERSION, Database
from backend.services import sync


def make_draft(client, body="First version.", title="A draft"):
    r = client.post("/drafts", json={"title": title, "body": body})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def patch(client, draft_id, **fields):
    r = client.patch(f"/drafts/{draft_id}", json=fields)
    assert r.status_code == 200, r.text
    return r.json()


def revisions(client, draft_id):
    r = client.get(f"/drafts/{draft_id}/revisions")
    assert r.status_code == 200, r.text
    return r.json()["revisions"]


def age_revisions(db, minutes):
    """Move every revision back in time, as if it had been made `minutes` ago."""
    with db.conn() as conn:
        conn.execute(
            "UPDATE draft_revisions SET created_at = datetime(created_at, ?)",
            (f"-{minutes} minutes",),
        )


def test_an_edit_keeps_the_version_before_it(client):
    draft_id = make_draft(client)
    patch(client, draft_id, body="Second version.")
    [rev] = revisions(client, draft_id)
    assert rev["origin"] == "edit"
    assert rev["title"] == "A draft"
    assert rev["word_count"] == 2
    body = client.get(f"/drafts/{draft_id}/revisions/{rev['id']}").json()["body"]
    assert body == "First version."


def test_a_save_that_leaves_the_body_alone_keeps_nothing(client):
    draft_id = make_draft(client)
    patch(client, draft_id, title="Renamed", status="final")
    patch(client, draft_id, body="First version.")
    assert revisions(client, draft_id) == []


def test_rapid_autosaves_share_one_revision(client, db):
    draft_id = make_draft(client, body="v0")
    for n in range(1, 6):
        patch(client, draft_id, body=f"v{n}")
    [rev] = revisions(client, draft_id)
    assert client.get(f"/drafts/{draft_id}/revisions/{rev['id']}").json()["body"] == "v0"

    # Five minutes on, the next autosave starts a new revision
    age_revisions(db, 6)
    patch(client, draft_id, body="v6")
    assert len(revisions(client, draft_id)) == 2


def test_each_origin_adds_its_own_revision(client):
    draft_id = make_draft(client, body="v0")
    patch(client, draft_id, body="v1")                       # edit
    patch(client, draft_id, body="v2", origin="assist")
    patch(client, draft_id, body="v3", origin="factcheck")
    client.post(f"/drafts/{draft_id}/append", json={"text": "more"})
    state.drafts.update(draft_id, body="v5", origin="style")
    patch(client, draft_id, body="v6")                       # edit again, after another origin
    origins = [r["origin"] for r in revisions(client, draft_id)]
    assert origins == ["edit", "style", "append", "factcheck", "assist", "edit"]


def test_assist_and_factcheck_are_never_coalesced(client):
    draft_id = make_draft(client, body="v0")
    patch(client, draft_id, body="v1", origin="assist")
    patch(client, draft_id, body="v2", origin="assist")
    assert len(revisions(client, draft_id)) == 2


def test_a_client_cannot_claim_a_server_side_origin(client):
    draft_id = make_draft(client)
    r = client.patch(f"/drafts/{draft_id}", json={"body": "x", "origin": "style"})
    assert r.status_code == 422


def test_style_apply_is_recorded_as_style(client, monkeypatch):
    from backend.services import style

    draft_id = make_draft(client, body="Before style.")
    monkeypatch.setattr(style, "revision", lambda d, body: ("After style.", []))
    monkeypatch.setattr(style, "mark_applied", lambda d: None)
    r = client.post(f"/drafts/{draft_id}/style/apply")
    assert r.status_code == 200, r.text
    [rev] = revisions(client, draft_id)
    assert rev["origin"] == "style"


def test_restore_puts_an_earlier_version_back_and_can_be_undone(client):
    draft_id = make_draft(client, body="Original.", title="Old title")
    patch(client, draft_id, body="Rewritten.", title="New title", origin="assist")
    [rev] = revisions(client, draft_id)

    r = client.post(f"/drafts/{draft_id}/revisions/{rev['id']}/restore")
    assert r.status_code == 200, r.text
    assert (r.json()["body"], r.json()["title"]) == ("Original.", "Old title")

    newest = revisions(client, draft_id)[0]
    assert newest["origin"] == "restore"
    undone = client.post(f"/drafts/{draft_id}/revisions/{newest['id']}/restore").json()
    assert (undone["body"], undone["title"]) == ("Rewritten.", "New title")


def test_a_revision_of_another_draft_is_not_found(client):
    a = make_draft(client, body="a0")
    b = make_draft(client, body="b0")
    patch(client, a, body="a1")
    [rev] = revisions(client, a)
    assert client.get(f"/drafts/{b}/revisions/{rev['id']}").status_code == 404
    assert client.post(f"/drafts/{b}/revisions/{rev['id']}/restore").status_code == 404
    assert client.get("/drafts/cmp-draft-missing/revisions").status_code == 404


def test_deleting_a_draft_deletes_its_revisions(client, db):
    draft_id = make_draft(client)
    patch(client, draft_id, body="changed")
    client.delete(f"/drafts/{draft_id}")
    with db.conn() as conn:
        n = conn.execute("SELECT COUNT(*) FROM draft_revisions").fetchone()[0]
    assert n == 0


def test_a_sync_that_replaces_the_body_keeps_the_old_one(db):
    state.drafts.create(title="T", body="cloud copy")
    draft = state.drafts.list()[0][0]
    data = {"id": draft.id, "title": "T", "body": "from the Mac", "status": "wip",
            "created_at": draft.created_at, "updated_at": draft.updated_at}
    assert sync.apply_entry(db, "draft", draft.id, "upsert", data) == "upserted"
    [rev] = state.drafts.list_revisions(draft.id)
    assert (rev.origin, rev.body) == ("sync", "cloud copy")
    # The same snapshot again changes nothing, so keeps nothing
    sync.apply_entry(db, "draft", draft.id, "upsert", data)
    assert len(state.drafts.list_revisions(draft.id)) == 1


def test_revisions_are_never_queued_for_sync(tmp_path):
    db = Database(tmp_path / "sync.db", track_sync=True)
    from backend.repositories import DraftsRepository

    drafts = DraftsRepository(db)
    draft = drafts.create(body="v0")
    drafts.update(draft.id, body="v1")
    with db.conn() as conn:
        types = {r[0] for r in conn.execute("SELECT entity_type FROM sync_outbox")}
    assert types == {"draft"}


def test_pruning_keeps_a_month_and_then_the_newest_of_each_day(db):
    draft = state.drafts.create(body="v0")
    with db.conn() as conn:
        for when, body in [
            ("-40 days", "old, morning"), ("-40 days", "old, evening"),   # same day
            ("-35 days", "old, another day"),
            ("-1 days", "recent, a"), ("-1 days", "recent, b"),
        ]:
            conn.execute(
                "INSERT INTO draft_revisions (draft_id, body, origin, created_at) "
                "VALUES (?, ?, 'edit', datetime('now', ?))",
                (draft.id, body, when),
            )
    assert state.drafts.prune_revisions() == 1
    kept = {r.body for r in state.drafts.list_revisions(draft.id)}
    assert kept == {"old, evening", "old, another day", "recent, a", "recent, b"}


def test_an_existing_database_gains_the_table(tmp_path):
    path = tmp_path / "old.db"
    Database(path)
    conn = sqlite3.connect(path)
    conn.execute("DROP TABLE draft_revisions")
    conn.execute("UPDATE schema_meta SET value = '7' WHERE key = 'version'")
    conn.commit()
    conn.close()

    db = Database(path)
    assert db.version() == SCHEMA_VERSION
    with db.conn() as c:
        c.execute("SELECT * FROM draft_revisions").fetchall()
