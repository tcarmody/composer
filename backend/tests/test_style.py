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
    r = client.post("/drafts", json={"title": "GPT-6", "body": body})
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
    for kept in ("# GPT-6 arrives", "## What's new", "**Why it matters:**", "*very*",
                 "developers\\_who", "- It costs less.",
                 "[the benchmark](https://example.com/b)"):
        assert kept in body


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
