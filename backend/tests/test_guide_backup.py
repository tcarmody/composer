"""
The style guides, backed up to the cloud: the local instance's sync sends each guide on this Mac
whenever its content changes, and the cloud keeps it on its volume, where its own style checks
find it. Only a name the checker reads a guide from is kept, and only a file that reads as one.
"""

from __future__ import annotations

import asyncio
import os
import shutil

import httpx
import pytest

from backend.config import config
from backend.services import style, sync

from .test_style import fresh_checks  # noqa: F401  (fixture)

DP = "DL.AI Data Points Style Guide.md"
KEY = "test-ingest-key"


def a_guide(title, n=25):
    return ("**%s**\n\n" % title + "\n\n".join(
        "RULE %s%d\n\nText %d." % ("ABC"[i % 3] * 3, i, i) for i in range(n))).encode()


@pytest.fixture
def mac(tmp_path, monkeypatch):
    """A Documents folder of our own, holding nothing yet, that the checker's profiles read."""
    from batchstyle import guide, profiles

    docs = tmp_path / "Documents"
    docs.mkdir()
    monkeypatch.setattr(guide, "LIKELY", [str(docs / "DL.AI The Batch Style Guide.md")])
    folder = tmp_path / "profiles"
    shutil.copytree(os.path.join(profiles.ROOT, "profiles"), folder)
    dp = folder / "data-points.yaml"
    dp.write_text(dp.read_text().replace("~/Documents/" + DP, str(docs / DP)))
    monkeypatch.setattr(profiles, "PROFILES_DIR", str(folder))
    monkeypatch.setattr(guide, "_default", None)
    profiles.reset()
    monkeypatch.setattr(sync, "_sent_guides", None)
    yield docs
    profiles.reset()


@pytest.fixture
def keyed(monkeypatch):
    monkeypatch.setattr(config, "INGEST_API_KEY", KEY)
    return {"X-Ingest-Key": KEY}


def test_the_cloud_keeps_a_guide_by_name(client, mac, keyed):
    assert client.put(f"/v1/sync/guides/{DP}", content=a_guide("DP")).status_code == 401
    r = client.put(f"/v1/sync/guides/{DP}", content=a_guide("DP"), headers=keyed)
    assert r.status_code == 200 and r.json()["name"] == DP
    assert client.get("/v1/sync/guides", headers=keyed).json()["guides"] == {DP: r.json()["sha256"]}
    # The cloud's own style checks now find it
    from batchstyle import profiles
    assert profiles.load("data-points").guide() is not None


def test_the_cloud_keeps_only_guides(client, mac, keyed):
    r = client.put("/v1/sync/guides/notes.md", content=a_guide("x"), headers=keyed)
    assert r.status_code == 400 and "isn't the name" in r.json()["detail"]
    r = client.put(f"/v1/sync/guides/{DP}", content=b"a note, not a guide", headers=keyed)
    assert r.status_code == 400
    assert client.get("/v1/sync/guides", headers=keyed).json()["guides"] == {}


def cloud(client, monkeypatch, calls):
    """Point the sync worker's HTTP at the test app, recording each call."""
    def handle(request: httpx.Request) -> httpx.Response:
        calls.append((request.method, request.url.path))
        r = client.request(request.method, request.url.path, content=request.content,
                           headers=dict(request.headers))
        return httpx.Response(r.status_code, content=r.content, headers=dict(r.headers))

    real = httpx.AsyncClient
    monkeypatch.setattr(sync.httpx, "AsyncClient",
                        lambda **kw: real(transport=httpx.MockTransport(handle), **kw))
    monkeypatch.setattr(config, "SYNC_TARGET_URL", "http://cloud.test")
    monkeypatch.setattr(config, "SYNC_API_KEY", KEY)


def test_the_mac_sends_a_guide_when_it_changes(client, mac, keyed, monkeypatch):
    calls = []
    cloud(client, monkeypatch, calls)
    assert asyncio.run(sync.push_guides()) == 0            # nothing on this Mac yet

    (mac / DP).write_bytes(a_guide("v1"))
    assert asyncio.run(sync.push_guides()) == 1
    assert asyncio.run(sync.push_guides()) == 0            # unchanged: not sent again
    (mac / DP).write_bytes(a_guide("v2"))
    assert asyncio.run(sync.push_guides()) == 1
    assert [c for c in calls if c[0] == "PUT"] == [("PUT", f"/v1/sync/guides/{DP}")] * 2

    stored = client.get("/v1/sync/guides", headers=keyed).json()["guides"]
    assert stored == {DP: style.local_guides()[0]["sha256"]}


def test_a_restart_doesnt_resend_what_the_cloud_has(client, mac, keyed, monkeypatch):
    calls = []
    cloud(client, monkeypatch, calls)
    (mac / DP).write_bytes(a_guide("v1"))
    asyncio.run(sync.push_guides())
    monkeypatch.setattr(sync, "_sent_guides", None)          # a new process
    calls.clear()
    assert asyncio.run(sync.push_guides()) == 0
    assert calls == [("GET", "/v1/sync/guides")]


def test_a_file_the_cloud_refuses_isnt_sent_again_until_it_changes(client, mac, keyed, monkeypatch):
    calls = []
    cloud(client, monkeypatch, calls)
    (mac / DP).write_bytes(b"just a few notes")
    assert asyncio.run(sync.push_guides()) == 0
    asyncio.run(sync.push_guides())
    assert len([c for c in calls if c[0] == "PUT"]) == 1
