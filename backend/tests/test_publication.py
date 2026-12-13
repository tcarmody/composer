"""
A draft's publication: which house style it's checked against. A draft starts with none (or
with its collection's), and nothing is ever checked against The Batch's guide by default. A
publication the checker has no profile for yet, or Other, is reported rather than checked.
"""

from __future__ import annotations

import os
import shutil

import pytest

from backend.config import state
from backend.services import style, sync

from .test_readiness import readiness
from .test_style import DRAFT, check, fresh_checks, model  # noqa: F401  (fixtures)


@pytest.fixture
def data_points(tmp_path, monkeypatch):
    """A Data Points profile, as the checker will have once its guide is written: The Batch's
    rules without the percent rule."""
    from batchstyle import profiles

    folder = tmp_path / "profiles"
    folder.mkdir()
    shutil.copy(os.path.join(profiles.PROFILES_DIR, "the-batch.yaml"), folder)
    (folder / "data-points.yaml").write_text(
        "name: Data Points\ninherits: the-batch\nrules:\n  disable: [percent-symbol]\n")
    monkeypatch.setattr(profiles, "PROFILES_DIR", str(folder))
    profiles.reset()
    yield
    profiles.reset()


def new_draft(client, **fields):
    r = client.post("/drafts", json={"title": "GPT-6", "body": DRAFT, **fields})
    assert r.status_code == 201, r.text
    return r.json()


# -- the field --------------------------------------------------------------------------------


def test_a_draft_starts_without_a_publication_and_can_be_given_one(client):
    draft = new_draft(client)
    assert draft["publication"] is None
    r = client.patch(f"/drafts/{draft['id']}", json={"publication": "data-points"})
    assert r.json()["publication"] == "data-points"
    # Patching something else leaves it alone
    r = client.patch(f"/drafts/{draft['id']}", json={"title": "New"})
    assert r.json()["publication"] == "data-points"
    assert client.patch(f"/drafts/{draft['id']}", json={"publication": "the-onion"}).status_code == 422


def test_a_compiled_draft_starts_with_its_collections_publication(client):
    c = client.post("/collections", json={"name": "Issue 300",
                                          "default_publication": "the-batch"}).json()
    assert c["default_publication"] == "the-batch"
    draft = client.post(f"/collections/{c['id']}/compile", json={}).json()
    assert draft["publication"] == "the-batch"

    plain = client.post("/collections", json={"name": "Loose"}).json()
    assert plain["default_publication"] is None
    assert client.post(f"/collections/{plain['id']}/compile", json={}).json()["publication"] is None
    r = client.patch(f"/collections/{plain['id']}", json={"default_publication": "data-points"})
    assert r.json()["default_publication"] == "data-points"


def test_the_publication_syncs(db):
    draft = state.drafts.create(title="T", body="x", publication="the-batch")
    snapshot = sync.build_snapshot(db, "draft", draft.id)
    assert snapshot["publication"] == "the-batch"
    snapshot["publication"] = "data-points"
    sync.apply_entry(db, "draft", draft.id, "upsert", snapshot)
    assert state.drafts.get(draft.id).publication == "data-points"

    c = state.collections.create(name="C", default_publication="the-batch")
    assert sync.build_snapshot(db, "collection", c.id)["default_publication"] == "the-batch"


# -- style checks -----------------------------------------------------------------------------


def test_a_draft_without_a_publication_isnt_style_checked(client):
    draft = new_draft(client)
    r = client.post(f"/drafts/{draft['id']}/style", json={"use_model": False})
    assert r.status_code == 400 and r.json()["detail"] == style.NO_PUBLICATION

    other = new_draft(client, publication="other")
    r = client.post(f"/drafts/{other['id']}/style", json={"use_model": False})
    assert r.status_code == 400 and r.json()["detail"] == style.OTHER_PUBLICATION


def test_a_publication_without_a_guide_yet_is_refused_not_checked_as_the_batch(client):
    draft = new_draft(client, publication="data-points")
    r = client.post(f"/drafts/{draft['id']}/style", json={"use_model": False})
    assert r.status_code == 400
    assert "can't check Data Points yet" in r.json()["detail"]


def test_a_draft_is_checked_against_its_own_publication(client, data_points):
    batch = new_draft(client, publication="the-batch")
    dp = new_draft(client, publication="data-points")
    b = check(client, batch["id"], use_model=False)
    d = check(client, dp["id"], use_model=False)
    assert (b["profile"], d["profile"]) == ("the-batch", "data-points")
    assert "95 percent" in b["revised"] and "95%" in d["revised"]


def test_changing_the_publication_starts_a_new_check(client, data_points):
    draft = new_draft(client, publication="the-batch")
    first = check(client, draft["id"], use_model=False)
    client.patch(f"/drafts/{draft['id']}", json={"publication": "data-points"})
    second = check(client, draft["id"], use_model=False)
    assert first["profile"] == "the-batch" and second["profile"] == "data-points"


def test_the_plans_list_the_publications_and_which_can_be_checked(client):
    pubs = {p["id"]: p for p in client.get("/style/plans").json()["publications"]}
    assert list(pubs) == ["the-batch", "data-points", "andrews-letter", "other"]
    assert pubs["the-batch"]["checkable"] is True
    assert pubs["data-points"]["checkable"] is False and pubs["other"]["checkable"] is False


def test_rule_stats_are_per_publication(client, model, data_points):
    draft = new_draft(client, publication="data-points")
    done = check(client, draft["id"])
    flag = next(f for f in done["flags"] if f["passage"] == "crushed")
    client.post(f"/drafts/{draft['id']}/style/flags/{flag['id']}", json={"action": "dismiss"})

    def dismissed(publication):
        stats = client.get(f"/style/rules/stats?publication={publication}").json()
        assert stats["publication"] == publication
        return sum(r["all_time"]["dismissed"] for r in stats["rules"])

    assert (dismissed("data-points"), dismissed("the-batch")) == (1, 0)
    assert client.get("/style/rules/stats?publication=other").status_code == 400


# -- the Ready tab ----------------------------------------------------------------------------


def test_ready_reports_style_by_publication(client, model):
    assert readiness(client, new_draft(client)["id"])["style"]["status"] == "no_publication"
    assert readiness(client, new_draft(client, publication="other")["id"])["style"]["status"] \
        == "not_applicable"
    assert readiness(client, new_draft(client, publication="data-points")["id"])["style"][
        "status"] == "no_profile"

    draft = new_draft(client, publication="the-batch")
    r = readiness(client, draft["id"])
    assert r["style"]["status"] == "never" and "Style not checked." in r["gaps"]

    done = check(client, draft["id"])
    open_flags = sum(1 for f in done["flags"] if f["status"] == "open")
    assert open_flags
    r = readiness(client, draft["id"])
    assert r["style"]["status"] == "current" and r["style"]["open"] == open_flags
    assert any("style flag" in g for g in r["gaps"])

    client.patch(f"/drafts/{draft['id']}", json={"body": DRAFT + "\n\nMore."})
    assert readiness(client, draft["id"])["style"]["status"] == "stale"
