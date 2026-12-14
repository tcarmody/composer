"""
Drafts repository.

Drafts are long-form work-in-progress documents. They can stand alone
or be members of a collection. Storage mirrors notes (markdown body +
optional title) with an additional status field for wip/final.

Every change to a draft's body first keeps the title and body as they
stood in `draft_revisions`, in the same transaction, labeled with what
made the change (its origin). The editor autosaves every second or so,
so an `edit` (or a `sync` on the cloud copy) adds a revision only when
the last one is more than five minutes old or came from something else;
style, fact-check, assist, append, and restore always add one. After 30
days a draft keeps one revision a day (`prune_revisions`). Revisions are
an undo history for this instance and are never queued for sync.
"""

from __future__ import annotations

import hashlib
import json
import sqlite3
import uuid
from dataclasses import dataclass
from typing import Literal

from ..database import Database

DraftStatus = Literal["wip", "final"]
RevisionOrigin = Literal["edit", "style", "factcheck", "assist", "append", "restore", "sync"]

# Origins that arrive in bursts (autosave, sync pushes), so one revision covers a few minutes
COALESCED_ORIGINS = frozenset({"edit", "sync"})
COALESCE_MINUTES = 5
# Revisions younger than this are all kept; older ones thin to the newest of each day
RETAIN_ALL_DAYS = 30


@dataclass
class Draft:
    id: str
    title: str | None
    body: str
    status: DraftStatus
    created_at: str
    updated_at: str
    # The Google Doc this draft was last sent to (Send to Google Docs)
    google_doc_id: str | None = None
    google_doc_url: str | None = None
    # The publication it's for (see schemas.Publication): None until the writer chooses
    publication: str | None = None


@dataclass
class DraftSource:
    id: int
    draft_id: str
    item_id: str
    excerpt: str | None
    added_at: str
    item_title: str | None
    item_author: str | None
    item_url: str | None


@dataclass
class DraftRevision:
    id: int
    draft_id: str
    title: str | None
    body: str
    origin: RevisionOrigin
    created_at: str

    @property
    def word_count(self) -> int:
        return len(self.body.split())


def _row_to_revision(row: sqlite3.Row) -> DraftRevision:
    return DraftRevision(
        id=row["id"],
        draft_id=row["draft_id"],
        title=row["title"],
        body=row["body"],
        origin=row["origin"],
        created_at=row["created_at"],
    )


def record_revision(
    conn: sqlite3.Connection,
    draft_id: str,
    *,
    title: str | None,
    body: str,
    origin: RevisionOrigin,
) -> bool:
    """Keep the draft's title and body as they stand before a change, inside the
    caller's transaction. Returns whether a revision was added: an autosave
    soon after another of the same origin is covered by that one."""
    if origin in COALESCED_ORIGINS:
        last = conn.execute(
            "SELECT origin, created_at > datetime('now', ?) AS recent "
            "FROM draft_revisions WHERE draft_id = ? ORDER BY id DESC LIMIT 1",
            (f"-{COALESCE_MINUTES} minutes", draft_id),
        ).fetchone()
        if last and last["origin"] == origin and last["recent"]:
            return False
    conn.execute(
        "INSERT INTO draft_revisions (draft_id, title, body, origin) VALUES (?, ?, ?, ?)",
        (draft_id, title, body, origin),
    )
    return True


def _row_to_draft(row: sqlite3.Row) -> Draft:
    return Draft(
        id=row["id"],
        title=row["title"],
        body=row["body"],
        status=row["status"],
        created_at=row["created_at"],
        updated_at=row["updated_at"],
        google_doc_id=row["google_doc_id"] if "google_doc_id" in row.keys() else None,
        google_doc_url=row["google_doc_url"] if "google_doc_url" in row.keys() else None,
        publication=row["publication"] if "publication" in row.keys() else None,
    )


# -- fact-check runs -----------------------------------------------------------------------


def body_hash(body: str) -> str:
    """What a stored check remembers of the body it read, to tell when it's out of date."""
    return hashlib.sha256(body.encode("utf-8")).hexdigest()


@dataclass
class FactCheckRun:
    draft_id: str
    body_hash: str
    result: dict
    dismissed: list[str]
    created_at: str


def _row_to_run(row: sqlite3.Row) -> FactCheckRun:
    return FactCheckRun(
        draft_id=row["draft_id"],
        body_hash=row["body_hash"],
        result=json.loads(row["result"]),
        dismissed=json.loads(row["dismissed"]),
        created_at=row["created_at"],
    )


class DraftsRepository:
    def __init__(self, db: Database):
        self.db = db

    def create(
        self,
        *,
        title: str | None = None,
        body: str = "",
        status: DraftStatus = "wip",
        publication: str | None = None,
    ) -> Draft:
        draft_id = f"cmp-draft-{uuid.uuid4().hex[:12]}"
        with self.db.conn() as conn:
            conn.execute(
                "INSERT INTO drafts (id, title, body, status, publication) "
                "VALUES (?, ?, ?, ?, ?)",
                (draft_id, title, body, status, publication),
            )
            self.db.enqueue_sync(conn, "draft", draft_id)
            row = conn.execute(
                "SELECT * FROM drafts WHERE id = ?", (draft_id,)
            ).fetchone()
            return _row_to_draft(row)

    def get(self, draft_id: str) -> Draft | None:
        with self.db.conn() as conn:
            row = conn.execute(
                "SELECT * FROM drafts WHERE id = ?", (draft_id,)
            ).fetchone()
            return _row_to_draft(row) if row else None

    def list(self, *, limit: int = 100, offset: int = 0) -> tuple[list[Draft], int]:
        with self.db.conn() as conn:
            total = conn.execute(
                "SELECT COUNT(*) AS n FROM drafts"
            ).fetchone()["n"]
            rows = conn.execute(
                "SELECT * FROM drafts ORDER BY updated_at DESC LIMIT ? OFFSET ?",
                (limit, offset),
            ).fetchall()
            return [_row_to_draft(r) for r in rows], total

    def update(
        self,
        draft_id: str,
        *,
        title: str | None = None,
        body: str | None = None,
        status: DraftStatus | None = None,
        origin: RevisionOrigin = "edit",
        publication: str | None = None,
    ) -> Draft | None:
        """Change the draft. A body that differs from the stored one first keeps the
        old version as a revision labeled `origin`."""
        sets: list[str] = []
        params: list[object] = []
        if title is not None:
            sets.append("title = ?")
            params.append(title)
        if body is not None:
            sets.append("body = ?")
            params.append(body)
        if status is not None:
            sets.append("status = ?")
            params.append(status)
        if publication is not None:
            sets.append("publication = ?")
            params.append(publication)
        if not sets:
            return self.get(draft_id)

        sets.append("updated_at = datetime('now')")
        params.append(draft_id)

        with self.db.conn() as conn:
            before = conn.execute(
                "SELECT title, body FROM drafts WHERE id = ?", (draft_id,)
            ).fetchone()
            if before is None:
                return None
            if body is not None and body != before["body"]:
                record_revision(
                    conn, draft_id, title=before["title"], body=before["body"], origin=origin
                )
            conn.execute(
                f"UPDATE drafts SET {', '.join(sets)} WHERE id = ?", params
            )
            row = conn.execute(
                "SELECT * FROM drafts WHERE id = ?", (draft_id,)
            ).fetchone()
            self.db.enqueue_sync(conn, "draft", draft_id)
            return _row_to_draft(row)

    def set_google_doc(self, draft_id: str, doc_id: str | None, url: str | None) -> Draft | None:
        """Record the Google Doc the draft was sent to. Leaves updated_at alone: the
        draft's text didn't change."""
        with self.db.conn() as conn:
            conn.execute(
                "UPDATE drafts SET google_doc_id = ?, google_doc_url = ? WHERE id = ?",
                (doc_id, url, draft_id),
            )
            self.db.enqueue_sync(conn, "draft", draft_id)
            row = conn.execute("SELECT * FROM drafts WHERE id = ?", (draft_id,)).fetchone()
        return _row_to_draft(row) if row else None

    def delete(self, draft_id: str) -> bool:
        with self.db.conn() as conn:
            cur = conn.execute("DELETE FROM drafts WHERE id = ?", (draft_id,))
            if cur.rowcount > 0:
                self.db.enqueue_sync(conn, "draft", draft_id, op="delete")
            return cur.rowcount > 0

    def append_body(
        self,
        draft_id: str,
        *,
        text: str,
        item_id: str | None = None,
        excerpt: str | None = None,
    ) -> Draft | None:
        """Append text to a draft's body, separated by a blank line, and
        optionally record the source item that contributed the excerpt."""
        with self.db.conn() as conn:
            row = conn.execute(
                "SELECT title, body FROM drafts WHERE id = ?", (draft_id,)
            ).fetchone()
            if row is None:
                return None
            existing = row["body"] or ""
            record_revision(conn, draft_id, title=row["title"], body=existing, origin="append")
            joiner = "" if existing == "" else ("\n\n" if not existing.endswith("\n\n") else "")
            new_body = existing + joiner + text
            conn.execute(
                "UPDATE drafts SET body = ?, updated_at = datetime('now') WHERE id = ?",
                (new_body, draft_id),
            )
            if item_id is not None:
                conn.execute(
                    "INSERT INTO draft_sources (draft_id, item_id, excerpt) VALUES (?, ?, ?)",
                    (draft_id, item_id, excerpt),
                )
            self.db.enqueue_sync(conn, "draft", draft_id)
            updated = conn.execute(
                "SELECT * FROM drafts WHERE id = ?", (draft_id,)
            ).fetchone()
            return _row_to_draft(updated) if updated else None

    def add_source_by_url(self, draft_id: str, *, url: str, excerpt: str | None) -> bool:
        """Record the library item at `url` as a source of the draft, once per item.
        Returns whether a source was added; an unknown URL or an item the draft
        already cites adds nothing."""
        with self.db.conn() as conn:
            row = conn.execute(
                "SELECT id FROM items WHERE url = ? ORDER BY promoted_at DESC LIMIT 1", (url,)
            ).fetchone()
            if row is None:
                return False
            already = conn.execute(
                "SELECT 1 FROM draft_sources WHERE draft_id = ? AND item_id = ?",
                (draft_id, row["id"]),
            ).fetchone()
            if already:
                return False
            conn.execute(
                "INSERT INTO draft_sources (draft_id, item_id, excerpt) VALUES (?, ?, ?)",
                (draft_id, row["id"], excerpt),
            )
            self.db.enqueue_sync(conn, "draft", draft_id)
            return True

    def list_sources(self, draft_id: str) -> list[DraftSource]:
        with self.db.conn() as conn:
            rows = conn.execute(
                """
                SELECT ds.id, ds.draft_id, ds.item_id, ds.excerpt, ds.added_at,
                       i.title AS item_title, i.author AS item_author, i.url AS item_url
                  FROM draft_sources ds
                  LEFT JOIN items i ON i.id = ds.item_id
                 WHERE ds.draft_id = ?
                 ORDER BY ds.added_at ASC
                """,
                (draft_id,),
            ).fetchall()
            return [
                DraftSource(
                    id=r["id"],
                    draft_id=r["draft_id"],
                    item_id=r["item_id"],
                    excerpt=r["excerpt"],
                    added_at=r["added_at"],
                    item_title=r["item_title"],
                    item_author=r["item_author"],
                    item_url=r["item_url"],
                )
                for r in rows
            ]

    def remove_source(self, draft_id: str, source_id: int) -> bool:
        with self.db.conn() as conn:
            cur = conn.execute(
                "DELETE FROM draft_sources WHERE draft_id = ? AND id = ?",
                (draft_id, source_id),
            )
            if cur.rowcount > 0:
                self.db.enqueue_sync(conn, "draft", draft_id)
            return cur.rowcount > 0

    # -- revisions -------------------------------------------------------------------------

    def list_revisions(self, draft_id: str) -> list[DraftRevision]:
        """The draft's earlier versions, newest first."""
        with self.db.conn() as conn:
            rows = conn.execute(
                "SELECT * FROM draft_revisions WHERE draft_id = ? ORDER BY id DESC",
                (draft_id,),
            ).fetchall()
            return [_row_to_revision(r) for r in rows]

    def get_revision(self, draft_id: str, revision_id: int) -> DraftRevision | None:
        with self.db.conn() as conn:
            row = conn.execute(
                "SELECT * FROM draft_revisions WHERE draft_id = ? AND id = ?",
                (draft_id, revision_id),
            ).fetchone()
            return _row_to_revision(row) if row else None

    def restore(self, draft_id: str, revision_id: int) -> Draft | None:
        """Put an earlier version's title and body back. The current version is kept
        as a revision first, so a restore can itself be undone. None if the draft or
        the revision isn't there."""
        with self.db.conn() as conn:
            current = conn.execute(
                "SELECT title, body FROM drafts WHERE id = ?", (draft_id,)
            ).fetchone()
            revision = conn.execute(
                "SELECT title, body FROM draft_revisions WHERE draft_id = ? AND id = ?",
                (draft_id, revision_id),
            ).fetchone()
            if current is None or revision is None:
                return None
            record_revision(
                conn, draft_id, title=current["title"], body=current["body"], origin="restore"
            )
            conn.execute(
                "UPDATE drafts SET title = ?, body = ?, updated_at = datetime('now') "
                "WHERE id = ?",
                (revision["title"], revision["body"], draft_id),
            )
            self.db.enqueue_sync(conn, "draft", draft_id)
            row = conn.execute("SELECT * FROM drafts WHERE id = ?", (draft_id,)).fetchone()
            return _row_to_draft(row)

    def prune_revisions(self) -> int:
        """Thin revisions older than RETAIN_ALL_DAYS to the newest of each day, per
        draft. Returns how many were removed."""
        with self.db.conn() as conn:
            cur = conn.execute(
                """
                DELETE FROM draft_revisions
                 WHERE created_at < datetime('now', ?)
                   AND id NOT IN (
                       SELECT MAX(id) FROM draft_revisions
                        GROUP BY draft_id, date(created_at)
                   )
                """,
                (f"-{RETAIN_ALL_DAYS} days",),
            )
            return cur.rowcount

    # -- fact-check runs ---------------------------------------------------------------------

    def record_factcheck(self, draft_id: str, *, body: str, result: dict) -> None:
        """Keep this whole-draft fact-check as the draft's last, replacing the one before
        (and what was dismissed in it). Does nothing if the draft is gone."""
        with self.db.conn() as conn:
            conn.execute(
                """
                INSERT INTO factcheck_runs (draft_id, body_hash, result)
                SELECT id, ?, ? FROM drafts WHERE id = ?
                ON CONFLICT(draft_id) DO UPDATE SET
                    body_hash = excluded.body_hash, result = excluded.result,
                    dismissed = '[]', created_at = datetime('now')
                """,
                (body_hash(body), json.dumps(result), draft_id),
            )


    def last_factcheck(self, draft_id: str) -> FactCheckRun | None:
        with self.db.conn() as conn:
            row = conn.execute(
                "SELECT * FROM factcheck_runs WHERE draft_id = ?", (draft_id,)
            ).fetchone()
            return _row_to_run(row) if row else None


    def dismiss_claim(self, draft_id: str, claim_id: str, dismissed: bool) -> FactCheckRun | None:
        """Set a claim of the last fact-check aside, or bring it back. None if there's no run."""
        with self.db.conn() as conn:
            row = conn.execute(
                "SELECT dismissed FROM factcheck_runs WHERE draft_id = ?", (draft_id,)
            ).fetchone()
            if row is None:
                return None
            ids = [i for i in json.loads(row["dismissed"]) if i != claim_id]
            if dismissed:
                ids.append(claim_id)
            conn.execute(
                "UPDATE factcheck_runs SET dismissed = ? WHERE draft_id = ?",
                (json.dumps(ids), draft_id),
            )
        return self.last_factcheck(draft_id)

    # -- style checks ------------------------------------------------------------------------

    def save_style_check(self, draft_id: str, *, markdown: str, applied: bool, analysis: bytes) -> None:
        """Keep the draft's style check, replacing the one before. Nothing if the draft is gone."""
        with self.db.conn() as conn:
            conn.execute(
                """
                INSERT INTO style_checks (draft_id, markdown, applied, analysis)
                SELECT id, ?, ?, ? FROM drafts WHERE id = ?
                ON CONFLICT(draft_id) DO UPDATE SET
                    markdown = excluded.markdown, applied = excluded.applied,
                    analysis = excluded.analysis, updated_at = datetime('now')
                """,
                (markdown, int(applied), analysis, draft_id),
            )

    def load_style_check(self, draft_id: str) -> tuple[str, bool, bytes] | None:
        """The kept check's Markdown, whether it was applied, and its analysis."""
        with self.db.conn() as conn:
            row = conn.execute(
                "SELECT markdown, applied, analysis FROM style_checks WHERE draft_id = ?",
                (draft_id,),
            ).fetchone()
            return (row["markdown"], bool(row["applied"]), bytes(row["analysis"])) if row else None

    def delete_style_check(self, draft_id: str) -> None:
        with self.db.conn() as conn:
            conn.execute("DELETE FROM style_checks WHERE draft_id = ?", (draft_id,))
