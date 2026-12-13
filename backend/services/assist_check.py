"""
What an AI Assist suggestion changed of the facts in its passage.

The check is the style tool's Pass 7, `batchstyle.verification.verify`: it compares a passage
with its rewrite and reports every number, quotation, link target, model name and proper name
that differs. It reads no style guide, so it is right for every publication.

Whether a difference is a problem depends on what the writer asked for:

| Action            | A fact removed | A fact added or altered          |
| ----------------- | -------------- | -------------------------------- |
| rewrite, tighten  | reported       | reported                         |
| expand            | reported       | reported (the prompt forbids it) |
| summarize         | allowed        | reported                         |
| audio             | allowed        | reported, except numbers, which  |
|                   |                | the audio prompt rounds          |

An alteration shows up as one removal and one addition (47 percent gone, 48 percent new), so
a summary that changes a figure is still reported through the addition.

The style tool comes from the vendor/style submodule. A checkout without it gets no check
(`None`), and the assist works as before.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass, field

logger = logging.getLogger(__name__)

# How verify marks the side a fact is missing from
ABSENT = "—"

REMOVALS_ALLOWED = {"summarize", "audio"}
NUMBERS_EXEMPT = {"audio"}


@dataclass
class ChangedFact:
    kind: str       # number | quotation | link | model name | proper name
    original: str   # as it stood in the passage, or "—" if the suggestion added it
    revised: str    # as it stands in the suggestion, or "—" if the suggestion dropped it
    detail: str


@dataclass
class AssistCheck:
    clean: bool
    changes: list[ChangedFact] = field(default_factory=list)


def _verifier():
    """The style tool's modules, or None when the submodule isn't installed."""
    try:
        from batchstyle import markdown, verification
    except ImportError:
        return None
    return markdown, verification


def _verify(action: str, before: str, after: str) -> AssistCheck | None:
    modules = _verifier()
    if modules is None:
        return None
    markdown, verification = modules
    # Both sides as the plain copy the verifier reads: Markdown markers dropped, links kept
    original = markdown.from_markdown(before).text
    revised = markdown.from_markdown(after).text
    report = verification.verify(original, revised)

    changes: list[ChangedFact] = []
    for d in report.discrepancies:
        removed = d.revised == ABSENT
        if removed and action in REMOVALS_ALLOWED:
            continue
        if d.kind == "number" and action in NUMBERS_EXEMPT:
            continue
        changes.append(ChangedFact(kind=d.kind, original=d.original, revised=d.revised, detail=d.detail))
    return AssistCheck(clean=not changes, changes=changes)


def check_assist(action: str, before: str, after: str) -> AssistCheck | None:
    """The facts `after` changed from `before`, for the given assist action.

    Never raises: a check that fails is logged and returns None, so the writer
    still gets the suggestion.
    """
    try:
        return _verify(action, before, after)
    except Exception:
        logger.exception("Assist fact check failed")
        return None
