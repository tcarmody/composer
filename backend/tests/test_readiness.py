"""
Readiness: the last whole-draft fact-check is kept, and GET /drafts/{id}/readiness turns it
into one list of what's still open, in the order it appears in the draft, along with what
wasn't checked. An edit makes the kept check out of date; POST runs it again only then.
"""

import json

from backend.services import factcheck
from backend.services.readiness import STYLE_NOT_CHECKED

from .test_factcheck_library import RoutingProvider, reply, text, use  # noqa: F401  (fixture)

BODY = "Mars has two moons. The Moon is made of cheese. Water boils at 50 C at sea level."


def web(verdict, explanation="", correction=None):
    return reply(text(json.dumps({
        "verdict": verdict, "explanation": explanation,
        "suggested_correction": correction, "sources": [],
    })))


def provider(**extra):
    # Extracted most important first, which isn't the order they appear in
    return RoutingProvider(
        ["Water boils at 50 C at sea level", "Mars has two moons", "The Moon is made of cheese"],
        web={
            "verify:\n\nWater boils": web("contradicted", "It boils at 100 C.", "Water boils at 100 C at sea level"),
            "verify:\n\nThe Moon is made": web("needs_context", "Only in folklore."),
        },
        **extra,
    )


def sse(body: bytes) -> list[tuple[str, dict]]:
    events = []
    for record in body.decode().split("\n\n"):
        lines = dict(line.split(": ", 1) for line in record.splitlines() if ": " in line)
        if "event" in lines:
            events.append((lines["event"], json.loads(lines["data"])))
    return events


def new_draft(client, body=BODY):
    return client.post("/drafts", json={"title": "T", "body": body}).json()["id"]


def fact_check(client, draft_id, selection=None):
    return sse(client.post(f"/drafts/{draft_id}/factcheck", json={"selection": selection}).content)


def readiness(client, draft_id):
    response = client.get(f"/drafts/{draft_id}/readiness")
    assert response.status_code == 200
    return response.json()


# ---------------------------------------------------------------------------


def test_a_draft_never_checked_lists_the_gaps(client):
    r = readiness(client, new_draft(client))
    assert r["ready"] is False
    assert r["factcheck"] == {"status": "never"}
    assert r["issues"] == []
    assert r["gaps"] == ["Fact-check not run.", STYLE_NOT_CHECKED]


def test_open_claims_are_listed_in_draft_order(client, use):
    use(provider())
    draft_id = new_draft(client)
    fact_check(client, draft_id)

    r = readiness(client, draft_id)
    assert r["factcheck"]["status"] == "current"
    assert r["factcheck"]["claims_checked"] == 3
    # The supported claim isn't open; the other two come in the order they're written
    assert [i["text"] for i in r["issues"]] == [
        "The Moon is made of cheese", "Water boils at 50 C at sea level",
    ]
    moon, water = r["issues"]
    assert moon["offset"] == BODY.index("The Moon") and moon["verdict"] == "needs_context"
    assert water["suggested_correction"] == "Water boils at 100 C at sea level"
    assert water["reason"] == "It boils at 100 C."
    assert r["open"] == 2 and r["ready"] is False
    assert r["gaps"] == [STYLE_NOT_CHECKED]


def test_an_edit_makes_the_check_out_of_date(client, use):
    use(provider())
    draft_id = new_draft(client)
    fact_check(client, draft_id)
    client.patch(f"/drafts/{draft_id}", json={"body": BODY + " More."})

    r = readiness(client, draft_id)
    assert r["factcheck"]["status"] == "stale"
    assert "Fact-check is out of date: the draft has changed since." in r["gaps"]
    assert len(r["issues"]) == 2  # still shown, as of the last check
    assert r["ready"] is False


def test_checking_a_selection_is_not_kept(client, use):
    use(provider())
    draft_id = new_draft(client)
    fact_check(client, draft_id, selection="Mars has two moons.")
    assert readiness(client, draft_id)["factcheck"] == {"status": "never"}


def test_dismissing_every_open_claim_makes_the_draft_ready(client, use):
    use(provider())
    draft_id = new_draft(client)
    fact_check(client, draft_id)

    r = client.post(f"/drafts/{draft_id}/readiness/dismiss", json={"claim_id": "c0"}).json()
    assert r["open"] == 1 and r["ready"] is False
    assert [i["dismissed"] for i in r["issues"]] == [False, True]

    r = client.post(f"/drafts/{draft_id}/readiness/dismiss", json={"claim_id": "c2"}).json()
    assert r["open"] == 0 and r["ready"] is True

    r = client.post(f"/drafts/{draft_id}/readiness/dismiss",
                    json={"claim_id": "c2", "dismissed": False}).json()
    assert r["open"] == 1

    # A new check starts over
    fact_check(client, draft_id)
    assert readiness(client, draft_id)["open"] == 2


def test_dismissing_without_a_check_is_refused(client):
    draft_id = new_draft(client)
    response = client.post(f"/drafts/{draft_id}/readiness/dismiss", json={"claim_id": "c0"})
    assert response.status_code == 409


def test_claims_past_the_cap_are_a_gap(client, use, monkeypatch):
    monkeypatch.setattr(factcheck, "MAX_CLAIMS", 2)
    use(provider())
    draft_id = new_draft(client)
    fact_check(client, draft_id)

    r = readiness(client, draft_id)
    assert r["factcheck"]["unchecked"] == ["The Moon is made of cheese"]
    assert "1 claim found but not checked." in r["gaps"]


def test_a_claim_the_library_contradicts_is_open_even_if_the_web_supports_it():
    from backend.repositories.drafts import Draft, FactCheckRun, body_hash
    from backend.services.readiness import readiness as build

    claim = {
        "id": "c0", "claim": "Mars has two moons", "offset": 0, "length": 18,
        "status": "verified", "verdict": "supported", "explanation": "NASA says two.",
        "suggested_correction": None,
        "library": {"verdict": "contradicted", "explanation": "Your notes say three.",
                    "suggested_correction": "Mars has three moons", "sources": []},
    }
    failed = {"id": "c1", "claim": "Water boils at 50 C", "offset": 40, "length": 19,
              "status": "failed", "error": "Web search timed out."}
    draft = Draft(id="d", title="T", body=BODY, status="wip", created_at="", updated_at="")
    run = FactCheckRun(draft_id="d", body_hash=body_hash(BODY),
                       result={"claims": [failed, claim], "unchecked": []}, dismissed=[], created_at="")

    issues = build(draft, run)["issues"]
    assert [i["claim_id"] for i in issues] == ["c0", "c1"]
    assert issues[0]["library_verdict"] == "contradicted"
    assert issues[0]["reason"] == "Your notes say three."
    assert issues[0]["suggested_correction"] == "Mars has three moons"
    assert issues[1]["status"] == "failed" and issues[1]["reason"] == "Web search timed out."


def test_post_checks_only_what_is_missing_or_out_of_date(client, use):
    p = use(provider())
    draft_id = new_draft(client)

    events = sse(client.post(f"/drafts/{draft_id}/readiness").content)
    assert [name for name, _ in events][0] == "extracted"
    assert events[-1][0] == "readiness"
    assert events[-1][1]["factcheck"]["status"] == "current"
    calls = len(p.calls)

    # Nothing changed, so nothing is checked again
    events = sse(client.post(f"/drafts/{draft_id}/readiness").content)
    assert [name for name, _ in events] == ["readiness"]
    assert len(p.calls) == calls

    client.patch(f"/drafts/{draft_id}", json={"body": BODY + " More."})
    events = sse(client.post(f"/drafts/{draft_id}/readiness").content)
    assert events[0][0] == "extracted" and events[-1][1]["factcheck"]["status"] == "current"
