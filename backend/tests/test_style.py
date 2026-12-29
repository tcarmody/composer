"""
The style checker on a draft: reading Composer's Markdown, deciding, and writing back.

The model is a stand-in that answers at once, so the background reading finishes inside the
request's stream.
"""

from __future__ import annotations

import json

import pytest

from backend.services import secret_store, style

DRAFT = """# GPT-6 arrives

OpenAI released GPT-6 on Tuesday.

## What's new

The newly-released model crushed rivals by 95% on [the benchmark](https://example.com/b), U.S. regulators said.

**Why it matters:** It is *very* important for developers\\_who build agents.

- It costs less."""


class StandIn:
    """Answers every reading pass; the diction pass flags "crushed"."""

    def __call__(self, *args, **kwargs):
        return self

    def structured(self, system, user, schema, tool_name="", tool_description="", **kw):
        if tool_name == "report_findings":
            if "diction" in system.split("\n")[0] and "crushed" in user:
                return {"findings": [{"passage": "crushed", "why": "Violence verb.",
                                      "proposal": "beat", "rule": "VIOLENCE",
                                      "confidence": "high", "needs_change": True}]}
            return {"findings": []}
        if tool_name == "write_repairs":
            return {"suggestions": []}
        return {"proposal": "", "why": "", "note": ""}


@pytest.fixture(autouse=True)
def fresh_checks(monkeypatch, tmp_path):
    monkeypatch.setattr(style, "_checks", {})
    monkeypatch.setattr(style, "_configured", False)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "")
    monkeypatch.setenv("GEMINI_API_KEY", "")
    monkeypatch.setattr(secret_store, "_secrets_path", lambda: tmp_path / "secrets.json")
    yield
    from batchstyle import llm

    llm.set_config_source(None)


@pytest.fixture
def model(monkeypatch):
    import batchstyle.pipeline as pipeline

    monkeypatch.setattr(pipeline, "Client", StandIn())
    monkeypatch.setattr(pipeline, "llm_available", lambda *a, **k: True)


def make_draft(client, body=DRAFT):
    r = client.post("/drafts", json={"title": "GPT-6", "body": body, "publication": "the-batch"})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def events(response):
    out = []
    for block in response.text.strip().split("\n\n"):
        lines = dict(line.split(": ", 1) for line in block.splitlines())
        out.append((lines["event"], json.loads(lines["data"])))
    return out


def check(client, draft_id, **body):
    r = client.post(f"/drafts/{draft_id}/style", json=body)
    assert r.status_code == 200, r.text
    evs = events(r)
    assert evs[0][0] == "started" and evs[-1][0] == "done"
    return evs[-1][1]


def test_the_plans_list_every_choice_and_the_guide(client):
    data = client.get("/style/plans").json()
    ids = [p["id"] for p in data["plans"]]
    assert "claude:claude-opus-5-5" in ids and "hybrid" in ids
    assert data["guide"]["bundled"] is True


def test_the_plans_report_the_checkers_version(client):
    import tomllib
    from pathlib import Path

    pyproject = Path(__file__).resolve().parents[2] / "vendor" / "style" / "pyproject.toml"
    expected = tomllib.loads(pyproject.read_text())["project"]["version"]
    assert client.get("/style/plans").json()["version"] == expected


def test_the_markdown_is_read_with_its_sections(client):
    draft_id = make_draft(client)
    done = check(client, draft_id, use_model=False)
    assert done["genre"]["genre"] == "news"
    assert "What's new:" in done["original"]
    assert {f["rule_id"] for f in done["fixes"]} >= {"percent-symbol", "us-periods"}


def test_each_fix_knows_where_it_sits_in_the_markdown(client):
    draft_id = make_draft(client)
    done = check(client, draft_id, use_model=False)
    fix = next(f for f in done["fixes"] if f["rule_id"] == "us-periods")
    start, end = done["markdown_spans"][fix["id"]]
    assert DRAFT[start:end] == "U.S."


def test_applying_writes_the_fixes_and_keeps_the_formatting(client):
    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    r = client.post(f"/drafts/{draft_id}/style/apply")
    assert r.status_code == 200, r.text
    assert r.json()["not_applied"] == []
    body = client.get(f"/drafts/{draft_id}").json()["body"]
    assert "95 percent" in body and "US regulators" in body
    for kept in ("# GPT-6 arrives", "## What’s new", "**Why it matters:**", "*very*",
                 "developers\\_who", "- It costs less.",
                 "[the benchmark](https://example.com/b)"):
        assert kept in body


def test_straight_quotes_become_curly_ones(client):
    draft_id = make_draft(client, body=(
        "# GPT-6 arrives\n\n"
        "OpenAI's model \"won't **ever** leak\" a customer's data, the company said in "
        "[its \"trust\" post](https://example.com/it's?q=\"a\").\n"))
    done = check(client, draft_id, use_model=False)
    assert {f["rule_id"] for f in done["fixes"]} == {"straight-quotes"}
    r = client.post(f"/drafts/{draft_id}/style/apply")
    assert r.status_code == 200, r.text
    assert r.json()["not_applied"] == []
    assert client.get(f"/drafts/{draft_id}").json()["body"] == (
        "# GPT-6 arrives\n\n"
        "OpenAI’s model “won’t **ever** leak” a customer’s data, the company said in "
        "[its “trust” post](https://example.com/it's?q=\"a\").\n")


def test_an_undone_fix_is_not_applied(client):
    draft_id = make_draft(client)
    done = check(client, draft_id, use_model=False)
    fix = next(f for f in done["fixes"] if f["rule_id"] == "us-periods")
    r = client.post(f"/drafts/{draft_id}/style/fixes/{fix['id']}", json={"reverted": True})
    assert r.status_code == 200
    client.post(f"/drafts/{draft_id}/style/apply")
    body = client.get(f"/drafts/{draft_id}").json()["body"]
    assert "U.S. regulators" in body and "95 percent" in body


def test_a_draft_edited_since_the_check_is_not_overwritten(client):
    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    client.patch(f"/drafts/{draft_id}", json={"body": DRAFT + "\n\nA new line."})
    assert client.get(f"/drafts/{draft_id}/style").json()["stale"] is True
    r = client.post(f"/drafts/{draft_id}/style/apply")
    assert r.status_code == 409
    assert "changed since it was checked" in r.json()["detail"]


def test_a_check_applied_once_is_spent(client):
    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    client.post(f"/drafts/{draft_id}/style/apply")
    assert client.post(f"/drafts/{draft_id}/style/apply").status_code == 409


def test_the_reading_passes_flags_arrive_and_an_accepted_one_is_applied(client, model):
    draft_id = make_draft(client)
    done = check(client, draft_id)
    assert done["reading"]["state"] == "done"
    flag = next(f for f in done["flags"] if f["passage"] == "crushed")
    r = client.post(f"/drafts/{draft_id}/style/flags/{flag['id']}", json={"action": "approve"})
    assert r.status_code == 200, r.text
    client.post(f"/drafts/{draft_id}/style/apply")
    body = client.get(f"/drafts/{draft_id}").json()["body"]
    assert "The newly released model beat rivals by 95 percent" in body


def test_a_refused_decision_keeps_its_status(client):
    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    r = client.post(f"/drafts/{draft_id}/style/flags/nope", json={"action": "approve"})
    assert r.status_code == 404
    r = client.post(f"/drafts/{draft_id}/style/flags/nope", json={"action": "frobnicate"})
    assert r.status_code == 404


def test_without_a_key_the_mechanical_fixes_still_run(client):
    draft_id = make_draft(client)
    done = check(client, draft_id)
    assert done["fixes"]
    assert any("No API key" in n for n in done["notes"])


def test_no_check_yet_is_a_404(client):
    draft_id = make_draft(client)
    assert client.get(f"/drafts/{draft_id}/style").status_code == 404
    assert client.post(f"/drafts/{draft_id}/style/apply").status_code == 404


def test_the_key_set_in_settings_reaches_the_checker(client):
    assert client.put("/v1/settings/llm-keys", json={"anthropic": "sk-ant-test"}).status_code == 200
    plans = {p["id"]: p for p in client.get("/style/plans").json()["plans"]}
    assert plans["claude:claude-opus-5-5"]["available"] is True
    assert plans["gemini:gemini-4-carbon"]["available"] is False
    assert client.put("/v1/settings/llm-keys", json={"gemini": "g-test"}).status_code == 200
    plans = {p["id"]: p for p in client.get("/style/plans").json()["plans"]}
    assert plans["gemini:gemini-4-carbon"]["available"] is True


def test_the_checker_names_composers_anthropic_workspace(client, monkeypatch):
    from backend.config import config
    from batchstyle import llm

    monkeypatch.setattr(config, "ANTHROPIC_WORKSPACE_ID", "wrkspc_composer")
    client.put("/v1/settings/llm-keys", json={"anthropic": "sk-ant-test"})
    style._configure()
    cfg = llm.load_config()
    assert cfg["anthropic_workspace_id"] == "wrkspc_composer"
    sdk = llm.claude_provider(cfg).client
    assert sdk.default_headers["anthropic-workspace-id"] == "wrkspc_composer"


# -- kept with the draft (item 12) ---------------------------------------------------------


def restart(monkeypatch):
    """What a backend restart does to checks in memory."""
    monkeypatch.setattr(style, "_checks", {})


def test_a_check_survives_a_restart_with_its_decisions(client, model, monkeypatch):
    draft_id = make_draft(client)
    done = check(client, draft_id)
    flag = next(f for f in done["flags"] if f["passage"] == "crushed")
    fix = next(f for f in done["fixes"] if f["rule_id"] == "us-periods")
    client.post(f"/drafts/{draft_id}/style/flags/{flag['id']}", json={"action": "approve"})
    client.post(f"/drafts/{draft_id}/style/fixes/{fix['id']}", json={"reverted": True})

    restart(monkeypatch)
    kept = client.get(f"/drafts/{draft_id}/style").json()
    assert kept["id"] == done["id"]
    assert next(f for f in kept["flags"] if f["id"] == flag["id"])["status"] == "approved"
    assert "beat rivals" in kept["revised"] and "U.S. regulators" in kept["revised"]
    assert kept["stale"] is False

    # And it still applies
    assert client.post(f"/drafts/{draft_id}/style/apply").status_code == 200
    body = client.get(f"/drafts/{draft_id}").json()["body"]
    assert "beat rivals" in body and "U.S. regulators" in body


def test_the_reading_passes_findings_are_kept_when_they_hand_in(client, model, monkeypatch):
    draft_id = make_draft(client)
    check(client, draft_id)
    restart(monkeypatch)
    kept = client.get(f"/drafts/{draft_id}/style").json()
    assert kept["reading"]["state"] == "done"
    assert any(f["passage"] == "crushed" for f in kept["flags"])


def test_a_check_says_done_only_once_its_findings_are_kept(client, model, monkeypatch):
    """The reading thread marks the analysis done, then saves it. A check that reported done in
    between would come back from a restart without its findings."""
    import threading
    import time

    real_save = style._save

    def slow_save(check):
        if threading.current_thread().name.startswith("reading-"):
            time.sleep(1.2)
        real_save(check)

    monkeypatch.setattr(style, "_save", slow_save)
    draft_id = make_draft(client)
    check(client, draft_id)
    restart(monkeypatch)
    kept = client.get(f"/drafts/{draft_id}/style").json()
    assert kept["reading"]["state"] == "done"
    assert any(f["passage"] == "crushed" for f in kept["flags"])


def test_a_kept_check_of_an_edited_draft_is_stale_and_cant_be_applied(client, monkeypatch):
    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    client.patch(f"/drafts/{draft_id}", json={"body": DRAFT + "\n\nA new line."})
    restart(monkeypatch)
    assert client.get(f"/drafts/{draft_id}/style").json()["stale"] is True
    r = client.post(f"/drafts/{draft_id}/style/apply")
    assert r.status_code == 409


def test_an_applied_check_stays_spent_after_a_restart(client, monkeypatch):
    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    client.post(f"/drafts/{draft_id}/style/apply")
    restart(monkeypatch)
    assert client.get(f"/drafts/{draft_id}/style").json()["applied"] is True
    assert client.post(f"/drafts/{draft_id}/style/apply").status_code == 409


def test_a_check_cut_off_mid_read_says_so(client, monkeypatch):
    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    kept = style.get(draft_id)
    with kept.analysis.lock:
        kept.analysis.reading = {"state": "running", "phase": "reading", "pending": ["Pass 4"],
                                 "done": [], "error": ""}
    style._save(kept)
    restart(monkeypatch)
    reading = client.get(f"/drafts/{draft_id}/style").json()["reading"]
    assert reading["state"] == "failed" and reading["error"] == "interrupted"


def test_a_kept_check_that_no_longer_loads_is_dropped(client, monkeypatch):
    from backend.config import state

    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    state.drafts.save_style_check(draft_id, markdown=DRAFT, applied=False, analysis=b"junk")
    restart(monkeypatch)
    assert client.get(f"/drafts/{draft_id}/style").status_code == 404
    assert state.drafts.load_style_check(draft_id) is None


def test_checking_an_unchanged_draft_again_resumes_the_last_check(client, model, monkeypatch):
    draft_id = make_draft(client)
    first = check(client, draft_id)
    flag = next(f for f in first["flags"] if f["passage"] == "crushed")
    client.post(f"/drafts/{draft_id}/style/flags/{flag['id']}", json={"action": "dismiss"})

    restart(monkeypatch)
    again = check(client, draft_id)
    assert again["id"] == first["id"]
    assert next(f for f in again["flags"] if f["id"] == flag["id"])["status"] == "dismissed"

    # Asked for, a fresh check starts over
    fresh = check(client, draft_id, fresh=True)
    assert fresh["id"] != first["id"]
    assert all(f["status"] == "open" for f in fresh["flags"])


def test_an_edited_draft_gets_a_new_check(client):
    draft_id = make_draft(client)
    first = check(client, draft_id, use_model=False)
    client.patch(f"/drafts/{draft_id}", json={"body": DRAFT + "\n\nMore."})
    assert check(client, draft_id, use_model=False)["id"] != first["id"]


def test_a_different_plan_or_mode_gets_a_new_check(client):
    draft_id = make_draft(client)
    first = check(client, draft_id, use_model=False)
    # This one ran without the model; asking for the model reads again
    assert check(client, draft_id)["id"] != first["id"]


def test_deleting_a_draft_deletes_its_check(client):
    from backend.config import state

    draft_id = make_draft(client)
    check(client, draft_id, use_model=False)
    assert state.drafts.load_style_check(draft_id) is not None
    client.delete(f"/drafts/{draft_id}")
    assert state.drafts.load_style_check(draft_id) is None


def test_rule_stats_count_what_was_shown_and_decided(client, model):
    draft_id = make_draft(client)
    done = check(client, draft_id)
    flag = next(f for f in done["flags"] if f["passage"] == "crushed")
    client.post(f"/drafts/{draft_id}/style/flags/{flag['id']}", json={"action": "dismiss"})

    stats = client.get("/style/rules/stats").json()
    row = next(r for r in stats["rules"] if r["rule_id"] == flag["rule_id"])
    assert row["all_time"]["shown"] >= 1
    assert row["all_time"]["dismissed"] == 1
    assert row["all_time"]["acceptance_rate"] == 0.0
    assert row["last_30_days"]["dismissed"] == 1
    assert stats["threshold"] >= 1
