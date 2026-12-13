"""
Readiness: one list of what's still open in a draft before it's published.

It reads the draft's last whole-draft fact-check (`factcheck_runs`) and says what wasn't
checked. The claims it lists are the ones the web didn't support, plus any the writer's own
library contradicts, in the order they appear in the draft. A check made before the
draft's latest edit is reported as out of date rather than dropped.

Style comes from the draft's last style check, for its publication. A draft without a
publication, set to Other, or for a publication the checker has no profile for yet is reported
as not checked rather than checked against another publication's guide. Open style flags are
listed in `gaps`; like the other gaps they don't block Ready. The Mac app adds its
proofreader's results on its side.
"""

from __future__ import annotations

from ..repositories.drafts import Draft, FactCheckRun, body_hash

# Web verdicts that leave a claim open
OPEN_VERDICTS = {"contradicted", "needs_context", "unverified"}



def _issue(claim: dict, dismissed: set[str]) -> dict | None:
    """The claim as an open issue, or None if nothing about it is open."""
    library = claim.get("library") or None
    failed = claim.get("status") == "failed"
    verdict = claim.get("verdict")
    library_disagrees = library is not None and library.get("verdict") == "contradicted"
    if not (failed or verdict in OPEN_VERDICTS or library_disagrees):
        return None
    if failed:
        reason = claim.get("error") or "The check failed."
    elif verdict in OPEN_VERDICTS:
        reason = claim.get("explanation") or ""
    else:  # the web supports it, but the writer's own source says otherwise
        reason = library.get("explanation") or "A source in your library says otherwise."
    return {
        "id": f"factcheck:{claim['id']}",
        "check": "factcheck",
        "claim_id": claim["id"],
        "text": claim["claim"],
        "offset": claim.get("offset"),
        "length": claim.get("length"),
        "status": "failed" if failed else "checked",
        "verdict": verdict,
        "library_verdict": library.get("verdict") if library else None,
        "reason": reason,
        "suggested_correction": (
            claim.get("suggested_correction")
            or (library.get("suggested_correction") if library_disagrees else None)
        ),
        "dismissed": claim["id"] in dismissed,
    }


def _in_draft_order(issues: list[dict]) -> list[dict]:
    """By position in the draft; claims that couldn't be placed go last, in check order."""
    return [
        issue
        for _, issue in sorted(
            enumerate(issues),
            key=lambda pair: (pair[1]["offset"] is None, pair[1]["offset"] or 0, pair[0]),
        )
    ]


def readiness(draft: Draft, run: FactCheckRun | None, style: dict | None = None) -> dict:
    """`style` is services.style.summary(draft); without it, style is reported as not
    checked."""
    gaps: list[str] = []
    issues: list[dict] = []
    if run is None:
        factcheck = {"status": "never"}
        gaps.append("Fact-check not run.")
    else:
        current = run.body_hash == body_hash(draft.body)
        claims = run.result.get("claims", [])
        unchecked = run.result.get("unchecked", [])
        factcheck = {
            "status": "current" if current else "stale",
            "checked_at": run.created_at,
            "claims_checked": len(claims),
            "found_in_library": run.result.get("found_in_library", 0),
            "unchecked": unchecked,
        }
        if not current:
            gaps.append("Fact-check is out of date: the draft has changed since.")
        if unchecked:
            n = len(unchecked)
            gaps.append(f"{n} claim{'' if n == 1 else 's'} found but not checked.")
        dismissed = set(run.dismissed)
        issues = _in_draft_order(
            [i for c in claims if (i := _issue(c, dismissed)) is not None]
        )
    if style is None:
        style = {"status": "never", "open": 0, "reason": "Style not checked."}
    if style.get("reason"):
        gaps.append(style["reason"])
    open_issues = [i for i in issues if not i["dismissed"]]
    return {
        # Ready means the fact-check is current and nothing it found is still open. What
        # wasn't checked (style, claims past the cap) is in `gaps`; it doesn't block.
        "ready": factcheck["status"] == "current" and not open_issues,
        "open": len(open_issues),
        "factcheck": factcheck,
        "style": style,
        "issues": issues,
        "gaps": gaps,
    }
