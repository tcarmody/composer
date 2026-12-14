"""
Fixtures: an app wired to a fresh SQLite file per test, and a fake LLM provider.

Pre-populating `state` makes the app's lifespan skip its own database setup,
so tests never touch data/composer.db.
"""

from __future__ import annotations

from types import SimpleNamespace

import pytest
from dpcommon.llm import AnthropicProvider, LLMResponse, StreamEnd
from fastapi.testclient import TestClient

from backend.config import config, state
from backend.database import Database
from backend.repositories import (
    ChunksRepository,
    CollectionsRepository,
    DraftsRepository,
    ItemRepository,
    NotesRepository,
)
from backend.services import llm


@pytest.fixture(autouse=True)
def no_committed_guides(tmp_path, monkeypatch):
    """The style checker reads the guides committed in vendor/style/guides/ first. A test that
    wants a guide supplies its own, so each test gets an empty guides folder instead."""
    from batchstyle import guide

    folder = tmp_path / "committed-guides"
    folder.mkdir()
    monkeypatch.setattr(guide, "REPO_GUIDES_DIR", str(folder))
    monkeypatch.setattr(guide, "_default", None)


@pytest.fixture(autouse=True)
def no_exa(monkeypatch):
    """A developer's own Exa key must never send a test's claims to Exa."""
    monkeypatch.delenv("EXA_API_KEY", raising=False)


@pytest.fixture(autouse=True)
def no_google(monkeypatch):
    """A developer's Google OAuth client must never reach Google from a test: without it
    every Google call stops at "not set up". Google tests set fake values."""
    monkeypatch.setattr(config, "GOOGLE_OAUTH_CLIENT_ID", "")
    monkeypatch.setattr(config, "GOOGLE_OAUTH_CLIENT_SECRET", "")


@pytest.fixture
def db(tmp_path, monkeypatch):
    monkeypatch.setattr(config, "DB_PATH", tmp_path / "composer.db")
    monkeypatch.setattr(config, "SYNC_TARGET_URL", "")
    database = Database(tmp_path / "composer.db", track_sync=False)
    monkeypatch.setattr(state, "db", database)
    monkeypatch.setattr(state, "items", ItemRepository(database))
    monkeypatch.setattr(state, "notes", NotesRepository(database))
    monkeypatch.setattr(state, "collections", CollectionsRepository(database))
    monkeypatch.setattr(state, "drafts", DraftsRepository(database))
    monkeypatch.setattr(state, "chunks", ChunksRepository(database))
    return database


@pytest.fixture
def client(db, monkeypatch):
    monkeypatch.setattr(config, "INGEST_API_KEY", "")
    indexed = []

    async def fake_index(item):
        indexed.append(item.id)
        return 0

    # Indexing embeds text through Voyage; ingest tests only need the item
    monkeypatch.setattr("backend.routes.ingest.index_item", fake_index)
    from backend.server import app

    with TestClient(app) as test_client:
        test_client.indexed = indexed
        yield test_client


class FakeProvider(AnthropicProvider):
    """
    Stands in for dpcommon's AnthropicProvider: records every call and replays
    queued responses. `messages` are SDK-like objects (stop_reason, content).
    A subclass, so dpcommon code that checks for Anthropic (the shared
    summarizer) takes the Anthropic path; it never builds an SDK client.
    """

    def __init__(self):
        self.calls: list[dict] = []
        self.texts: list[str] = []
        self.messages: list = []
        self.stream_items: list = ["Hello", " world", StreamEnd(stop_reason="end_turn")]
        self.error: BaseException | None = None

    def _record(self, kind, kwargs):
        self.calls.append({"kind": kind, **kwargs})
        if self.error is not None:
            raise self.error

    async def complete_async(self, user_prompt, **kwargs):
        self._record("complete", {"user_prompt": user_prompt, **kwargs})
        return LLMResponse(text=self.texts.pop(0), model=kwargs.get("model") or "fake")

    async def create_message_async(self, **kwargs):
        self._record("message", kwargs)
        return self.messages.pop(0)

    async def stream_chat_async(self, messages, **kwargs):
        self._record("stream", {"messages": messages, **kwargs})
        for item in self.stream_items:
            yield item


def message(*texts, stop_reason="end_turn"):
    return SimpleNamespace(
        stop_reason=stop_reason,
        content=[SimpleNamespace(type="text", text=t) for t in texts],
    )


@pytest.fixture
def fake_llm(monkeypatch):
    provider = FakeProvider()
    monkeypatch.setattr(llm, "get_provider", lambda: provider)
    return provider


@pytest.fixture
def no_llm_key(monkeypatch):
    monkeypatch.setattr(llm, "get_provider", lambda: None)
