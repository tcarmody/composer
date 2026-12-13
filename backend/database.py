"""
Database - SQLite operations for Composer.

Uses raw SQLite (no ORM). Schema is created on Database init; future
migrations are tracked in the `schema_meta` table.
"""

import sqlite3
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator


SCHEMA_VERSION = 13


class Database:
    def __init__(self, db_path: Path, *, track_sync: bool = False):
        self.db_path = db_path
        self.track_sync = track_sync
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._init_schema()

    @contextmanager
    def _conn(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(self.db_path)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        conn.execute("PRAGMA journal_mode = WAL")
        conn.execute("PRAGMA synchronous = NORMAL")
        conn.execute("PRAGMA busy_timeout = 5000")
        try:
            yield conn
            conn.commit()
        finally:
            conn.close()

    @contextmanager
    def conn(self) -> Iterator[sqlite3.Connection]:
        """Public connection accessor for repositories."""
        with self._conn() as conn:
            yield conn

    def _init_schema(self):
        with self._conn() as conn:
            conn.executescript("""
                CREATE TABLE IF NOT EXISTS schema_meta (
                    key   TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS items (
                    id             TEXT PRIMARY KEY,
                    source         TEXT NOT NULL,
                    source_ref     TEXT,
                    url            TEXT,
                    title          TEXT NOT NULL,
                    author         TEXT,
                    published_at   TEXT,
                    promoted_at    TEXT NOT NULL DEFAULT (datetime('now')),
                    content        TEXT,
                    summary        TEXT,
                    key_points     TEXT,
                    keywords       TEXT,
                    related_links  TEXT,
                    metadata       TEXT,
                    archived_at    TEXT
                );

                CREATE UNIQUE INDEX IF NOT EXISTS idx_items_source_ref
                    ON items(source, source_ref)
                    WHERE source_ref IS NOT NULL;

                CREATE INDEX IF NOT EXISTS idx_items_promoted_at
                    ON items(promoted_at DESC);

                CREATE INDEX IF NOT EXISTS idx_items_archived
                    ON items(archived_at)
                    WHERE archived_at IS NULL;

                CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
                    title, author, summary, content, keywords,
                    content='items', content_rowid='rowid'
                );

                CREATE TRIGGER IF NOT EXISTS items_ai AFTER INSERT ON items BEGIN
                    INSERT INTO items_fts(rowid, title, author, summary, content, keywords)
                    VALUES (new.rowid, new.title, new.author, new.summary, new.content, new.keywords);
                END;

                CREATE TRIGGER IF NOT EXISTS items_ad AFTER DELETE ON items BEGIN
                    INSERT INTO items_fts(items_fts, rowid, title, author, summary, content, keywords)
                    VALUES ('delete', old.rowid, old.title, old.author, old.summary, old.content, old.keywords);
                END;

                CREATE TRIGGER IF NOT EXISTS items_au AFTER UPDATE ON items BEGIN
                    INSERT INTO items_fts(items_fts, rowid, title, author, summary, content, keywords)
                    VALUES ('delete', old.rowid, old.title, old.author, old.summary, old.content, old.keywords);
                    INSERT INTO items_fts(rowid, title, author, summary, content, keywords)
                    VALUES (new.rowid, new.title, new.author, new.summary, new.content, new.keywords);
                END;

                CREATE TABLE IF NOT EXISTS notes (
                    id         TEXT PRIMARY KEY,
                    title      TEXT,
                    body       TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL DEFAULT (datetime('now')),
                    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
                );

                CREATE INDEX IF NOT EXISTS idx_notes_updated_at
                    ON notes(updated_at DESC);

                CREATE TABLE IF NOT EXISTS item_notes (
                    item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
                    anchor  TEXT,
                    PRIMARY KEY (item_id, note_id)
                );

                CREATE INDEX IF NOT EXISTS idx_item_notes_note ON item_notes(note_id);

                CREATE TABLE IF NOT EXISTS collections (
                    id          TEXT PRIMARY KEY,
                    name        TEXT NOT NULL,
                    description TEXT,
                    created_at  TEXT NOT NULL DEFAULT (datetime('now'))
                );

                CREATE INDEX IF NOT EXISTS idx_collections_created_at
                    ON collections(created_at DESC);

                CREATE TABLE IF NOT EXISTS collection_members (
                    collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
                    member_type   TEXT NOT NULL CHECK (member_type IN ('item', 'note', 'draft')),
                    member_id     TEXT NOT NULL,
                    position      INTEGER NOT NULL,
                    PRIMARY KEY (collection_id, member_type, member_id)
                );

                CREATE INDEX IF NOT EXISTS idx_collection_members_order
                    ON collection_members(collection_id, position);

                CREATE TABLE IF NOT EXISTS drafts (
                    id         TEXT PRIMARY KEY,
                    title      TEXT,
                    body       TEXT NOT NULL DEFAULT '',
                    status     TEXT NOT NULL DEFAULT 'wip'
                               CHECK (status IN ('wip', 'final')),
                    created_at TEXT NOT NULL DEFAULT (datetime('now')),
                    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
                );

                CREATE INDEX IF NOT EXISTS idx_drafts_updated_at
                    ON drafts(updated_at DESC);

                CREATE TABLE IF NOT EXISTS draft_sources (
                    id        INTEGER PRIMARY KEY AUTOINCREMENT,
                    draft_id  TEXT NOT NULL REFERENCES drafts(id) ON DELETE CASCADE,
                    item_id   TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                    excerpt   TEXT,
                    added_at  TEXT NOT NULL DEFAULT (datetime('now'))
                );

                CREATE INDEX IF NOT EXISTS idx_draft_sources_draft
                    ON draft_sources(draft_id, added_at DESC);
                CREATE INDEX IF NOT EXISTS idx_draft_sources_item
                    ON draft_sources(item_id);

                -- A draft's earlier versions: each row is the title and body as they stood
                -- just before a change, and `origin` says what made the change. Local only:
                -- never queued for sync. Version 8.
                CREATE TABLE IF NOT EXISTS draft_revisions (
                    id         INTEGER PRIMARY KEY AUTOINCREMENT,
                    draft_id   TEXT NOT NULL REFERENCES drafts(id) ON DELETE CASCADE,
                    title      TEXT,
                    body       TEXT NOT NULL,
                    origin     TEXT NOT NULL
                               CHECK (origin IN ('edit', 'style', 'factcheck', 'assist',
                                                 'append', 'restore', 'sync')),
                    created_at TEXT NOT NULL DEFAULT (datetime('now'))
                );

                CREATE INDEX IF NOT EXISTS idx_draft_revisions_draft
                    ON draft_revisions(draft_id, id DESC);

                -- The last whole-draft fact-check of each draft, kept so the Ready tab can
                -- show it after the panel closes. `body_hash` is the body it checked, so a
                -- later edit shows as out of date; `result` is the claims and verdicts as
                -- JSON; `dismissed` is a JSON list of claim ids the writer set aside.
                -- Local only: never queued for sync. Version 9.
                -- Each draft's style check, so a restart or deploy doesn't throw away the
                -- writer's decisions: the Markdown it read, whether its changes were written
                -- into the draft, and the checker's analysis with its decisions, serialized by
                -- batchstyle.analysis_store. Local only: never queued for sync. Version 10.
                CREATE TABLE IF NOT EXISTS style_checks (
                    draft_id   TEXT PRIMARY KEY REFERENCES drafts(id) ON DELETE CASCADE,
                    markdown   TEXT NOT NULL,
                    applied    INTEGER NOT NULL DEFAULT 0,
                    analysis   BLOB NOT NULL,
                    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
                );

                CREATE TABLE IF NOT EXISTS factcheck_runs (
                    draft_id   TEXT PRIMARY KEY REFERENCES drafts(id) ON DELETE CASCADE,
                    body_hash  TEXT NOT NULL,
                    result     TEXT NOT NULL,
                    dismissed  TEXT NOT NULL DEFAULT '[]',
                    created_at TEXT NOT NULL DEFAULT (datetime('now'))
                );

                CREATE TABLE IF NOT EXISTS chunks (
                    id           TEXT PRIMARY KEY,
                    source_type  TEXT NOT NULL
                                 CHECK (source_type IN ('item', 'note', 'draft')),
                    source_id    TEXT NOT NULL,
                    chunk_index  INTEGER NOT NULL,
                    content      TEXT NOT NULL,
                    embedding    BLOB,
                    model        TEXT,
                    updated_at   TEXT NOT NULL DEFAULT (datetime('now')),
                    UNIQUE (source_type, source_id, chunk_index)
                );

                CREATE INDEX IF NOT EXISTS idx_chunks_source
                    ON chunks(source_type, source_id);

                CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(
                    content,
                    content='chunks', content_rowid='rowid'
                );

                CREATE TRIGGER IF NOT EXISTS chunks_ai AFTER INSERT ON chunks BEGIN
                    INSERT INTO chunks_fts(rowid, content)
                    VALUES (new.rowid, new.content);
                END;

                CREATE TRIGGER IF NOT EXISTS chunks_ad AFTER DELETE ON chunks BEGIN
                    INSERT INTO chunks_fts(chunks_fts, rowid, content)
                    VALUES ('delete', old.rowid, old.content);
                END;

                CREATE TRIGGER IF NOT EXISTS chunks_au AFTER UPDATE ON chunks BEGIN
                    INSERT INTO chunks_fts(chunks_fts, rowid, content)
                    VALUES ('delete', old.rowid, old.content);
                    INSERT INTO chunks_fts(rowid, content)
                    VALUES (new.rowid, new.content);
                END;

                CREATE TABLE IF NOT EXISTS sync_outbox (
                    seq         INTEGER PRIMARY KEY AUTOINCREMENT,
                    entity_type TEXT NOT NULL
                                CHECK (entity_type IN
                                       ('item', 'note', 'draft', 'collection')),
                    entity_id   TEXT NOT NULL,
                    op          TEXT NOT NULL CHECK (op IN ('upsert', 'delete')),
                    queued_at   TEXT NOT NULL DEFAULT (datetime('now'))
                );
            """)
            # Columns added after a table was first created. Version 11: items.briefs,
            # the newsletter briefs DataPoints sent with the item (JSON list). Version 12:
            # the Google Doc a draft was sent to. Version 13: the publication a draft is for,
            # which chooses its style checks, and a collection's default for drafts compiled
            # from it.
            for table, column, decl in (
                ("items", "briefs", "TEXT"),
                ("drafts", "google_doc_id", "TEXT"),
                ("drafts", "google_doc_url", "TEXT"),
                ("drafts", "publication", "TEXT"),
                ("collections", "default_publication", "TEXT"),
            ):
                have = {r[1] for r in conn.execute(f"PRAGMA table_info({table})")}
                if column not in have:
                    conn.execute(f"ALTER TABLE {table} ADD COLUMN {column} {decl}")
            conn.execute(
                "INSERT OR REPLACE INTO schema_meta(key, value) VALUES (?, ?)",
                ("version", str(SCHEMA_VERSION)),
            )

    def enqueue_sync(
        self,
        conn: sqlite3.Connection,
        entity_type: str,
        entity_id: str,
        op: str = "upsert",
    ) -> None:
        """
        Record a mutation in the sync outbox, inside the caller's
        transaction so the entry rolls back with the write it tracks.
        No-op unless this instance pushes to a sync target (track_sync).
        """
        if not self.track_sync:
            return
        conn.execute(
            "INSERT INTO sync_outbox (entity_type, entity_id, op) VALUES (?, ?, ?)",
            (entity_type, entity_id, op),
        )

    def version(self) -> int:
        with self._conn() as conn:
            row = conn.execute(
                "SELECT value FROM schema_meta WHERE key = 'version'"
            ).fetchone()
            return int(row["value"]) if row else 0
