"""
AI Assist suggestions come back with a check of the facts they changed.

The check is the style tool's Pass 7 (`batchstyle.verification.verify`): it compares a passage
with its rewrite and reports every number, name, quotation and link that differs. It reads no
style guide, so it applies to every publication. What counts as a problem depends on the action:
a summary may drop detail, and an audio script rounds its figures on purpose.
"""

import pytest

from backend.services import assist_check

PASSAGE = (
    "Acme's Widget-3 model scored 47 percent on the Zebra benchmark, "
    'according to [the paper](https://arxiv.org/abs/2601.00001). Jane Doe called it "a step change."'
)


def kinds(check):
    return sorted((c.kind, c.original, c.revised) for c in check.changes)


def test_a_tightened_passage_that_changes_a_figure_is_flagged():
    after = PASSAGE.replace("47 percent", "48 percent")
    check = assist_check.check_assist("tighten", PASSAGE, after)
    assert not check.clean
    assert ("number", "—", "48%") in kinds(check) or ("number", "—", "48 percent") in kinds(check)


def test_a_faithful_rewrite_is_clean():
    after = PASSAGE.replace("scored", "achieved")
    check = assist_check.check_assist("rewrite", PASSAGE, after)
    assert check.clean, kinds(check)


def test_a_summary_may_drop_facts_but_not_add_them():
    dropped = "Acme's Widget-3 model scored 47 percent on the Zebra benchmark."
    assert assist_check.check_assist("summarize", PASSAGE, dropped).clean

    invented = dropped + " It cost $2 million to train."
    check = assist_check.check_assist("summarize", PASSAGE, invented)
    assert not check.clean
    assert all(c.original == "—" for c in check.changes)


def test_expand_may_not_invent_figures():
    after = PASSAGE + " The model has 70 billion parameters."
    check = assist_check.check_assist("expand", PASSAGE, after)
    assert not check.clean


def test_audio_rounds_figures_freely_but_a_changed_name_is_flagged():
    after = (
        "Acme's Widget-3 model scored about fifty percent on the Zulu benchmark. "
        'Jane Doe called it "a step change."'
    )
    check = assist_check.check_assist("audio", PASSAGE, after)
    assert not check.clean
    assert {c.kind for c in check.changes} == {"proper name"}
    assert [c.revised for c in check.changes] == ["Zulu"]


def test_a_name_opening_a_sentence_is_not_counted():
    # The verifier skips a capitalized word that starts a sentence, since every sentence
    # starts with one. A first name changed there goes unreported: a known limit of Pass 7.
    after = PASSAGE.replace("Jane Doe", "John Doe")
    assert assist_check.check_assist("rewrite", PASSAGE, after).clean


def test_markdown_formatting_alone_is_not_a_change():
    md = "**Acme's** Widget-3 scored *47 percent*, per [the paper](https://arxiv.org/abs/2601.00001)."
    plain = "Acme's Widget-3 scored 47 percent, per [the paper](https://arxiv.org/abs/2601.00001)."
    assert assist_check.check_assist("rewrite", md, plain).clean


def test_no_check_when_the_style_tool_is_missing(monkeypatch):
    monkeypatch.setattr(assist_check, "_verifier", lambda: None)
    assert assist_check.check_assist("rewrite", PASSAGE, PASSAGE + " 99") is None


# --- through the route --------------------------------------------------------------


@pytest.mark.parametrize("selected", [True, False])
def test_the_assist_route_returns_the_check(client, fake_llm, selected):
    draft = client.post("/drafts", json={"title": "t", "body": PASSAGE}).json()
    fake_llm.texts.append(PASSAGE.replace("47 percent", "48 percent"))
    body = {"action": "tighten"}
    if selected:
        body["selection"] = PASSAGE
    r = client.post(f"/drafts/{draft['id']}/assist", json=body)
    assert r.status_code == 200, r.text
    data = r.json()
    assert data["suggestion"].startswith("Acme's")
    assert data["check"]["clean"] is False
    assert any(c["kind"] == "number" for c in data["check"]["changes"])


def test_a_failing_check_never_fails_the_assist(client, fake_llm, monkeypatch):
    def broken(*args, **kwargs):
        raise RuntimeError("verifier crashed")

    monkeypatch.setattr(assist_check, "_verify", broken)
    draft = client.post("/drafts", json={"title": "t", "body": PASSAGE}).json()
    fake_llm.texts.append(PASSAGE)
    r = client.post(f"/drafts/{draft['id']}/assist", json={"action": "rewrite"})
    assert r.status_code == 200
    assert r.json()["check"] is None
