"""
The Batch style checker, run on a draft.

The checker is the `batchstyle` library from the vendor/style submodule (see its README,
"Embedding the tool in another application"). This module is the seam between it and Composer:

- **Markdown in and out.** A draft's body is Markdown as Composer's editors write it. The checker
  reads plain copy, so the body is translated with `batchstyle.markdown`, and an accepted
  revision is written back into the Markdown touching only the words that changed. A change the
  translation cannot write safely (one that would cut a bold run in two, say) is returned for
  the writer to make by hand rather than written badly.
- **Keys and choices from Composer's Settings.** The Anthropic and Gemini keys come from the
  secret store, read on every call, so a key changed in Settings applies to the next check.
  The checker's Claude calls carry Composer's `ANTHROPIC_WORKSPACE_ID`, as Composer's own do.
  `STYLE_PLAN` chooses the default models (see `batchstyle.llm.plans`).
- **One check per draft, kept with the draft.** A check is the checker's analysis plus the
  Markdown it read. The reading passes run in the background, so a check returns as soon as the
  mechanical fixes are made and fills in as the passes report. Decisions on it (accept, reject,
  edit, undo a fix) are the checker's own (`batchstyle.session`). Each check is held in memory
  and saved to the `style_checks` table (serialized by `batchstyle.analysis_store`) after the
  mechanical stage, when the reading passes or a rewrite finish, after each decision, and on
  apply, so a restart or deploy loses nothing. A check missing from memory is loaded from
  there; one the restart caught mid-read says the passes were interrupted. Starting a check on a
  draft that hasn't changed since its last one resumes that one, decisions and all, unless
  asked for a fresh one.
- **Applying is guarded.** The revision is written only if the draft's body is still the
  Markdown the check read. Otherwise the positions no longer fit, and the writer runs the check
  again.

The checker's working files (its dismissal record, uploaded guides) live in a `style/` folder
beside Composer's database.
"""

from __future__ import annotations

import asyncio
import logging
import os
import threading
from dataclasses import dataclass, field

from ..config import config, state
from . import secret_store

logger = logging.getLogger(__name__)

_configured = False
_configure_lock = threading.Lock()


def _configure() -> None:
    """Point the checker at Composer's data folder and Settings. Once per process."""
    global _configured
    with _configure_lock:
        if _configured:
            return
        folder = config.DB_PATH.parent / "style"
        folder.mkdir(parents=True, exist_ok=True)
        os.environ["BATCH_DATA_DIR"] = str(folder)
        from batchstyle import llm

        llm.set_config_source(_style_config)
        _configured = True


def _style_config() -> dict:
    # None keeps what the checker would otherwise read, so an unset key here does not hide one
    # set in the environment.
    return {
        "api_key": secret_store.get("anthropic") or None,
        # The same workspace Composer's own Claude calls name (services/llm.py)
        "anthropic_workspace_id": config.ANTHROPIC_WORKSPACE_ID or None,
        "gemini_api_key": secret_store.get("gemini") or None,
        "plan": config.STYLE_PLAN or None,
    }


class StyleError(Exception):
    """A request the checker refused, with the HTTP status to answer with."""

    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


@dataclass
class StyleCheck:
    draft_id: str
    markdown: str          # the body the check read
    analysis: object       # batchstyle.pipeline.Analysis
    applied: bool = False  # its revision has been written into the draft
    lock: threading.Lock = field(default_factory=threading.Lock)
    # The (reading, rewriting) states the last save kept. A background pass marks its work
    # done and only then saves it, so until a save catches up the check isn't finished.
    kept: tuple = ()


def _states(analysis) -> tuple:
    return (analysis.reading.get("state"), analysis.rewriting.get("state"))


_checks: dict[str, StyleCheck] = {}
_checks_lock = threading.Lock()


def _save(check: StyleCheck) -> None:
    """Keep the check in the database. A failure is logged, not raised: the check in memory
    still works, it just won't outlast a restart."""
    from batchstyle import analysis_store

    a = check.analysis
    with a.lock:
        states = _states(a)
    try:
        with a.lock:
            blob = analysis_store.dumps(a)
        if state.drafts is not None:
            state.drafts.save_style_check(check.draft_id, markdown=check.markdown,
                                          applied=check.applied, analysis=blob)
    except Exception:                                            # noqa: BLE001
        logger.exception("Couldn't keep the style check for draft %s", check.draft_id)
    finally:
        # Even after a failed save, so a check that can't be kept still finishes
        check.kept = states


def _restore(draft_id: str) -> StyleCheck | None:
    """The kept check, from the database, or None. One that no longer loads against this
    version of the checker is deleted."""
    from batchstyle import analysis_store, jobs

    if state.drafts is None:
        return None
    _configure()
    kept = state.drafts.load_style_check(draft_id)
    if kept is None:
        return None
    markdown, applied, blob = kept
    analysis = analysis_store.loads(blob)
    if analysis is None:
        state.drafts.delete_style_check(draft_id)
        return None
    # Passes a restart cut off will never report: say so rather than wait for them
    jobs.settle_interrupted(analysis)
    with analysis.lock:
        if analysis.rewriting.get("state") == "running" and not jobs.running(analysis.id):
            analysis.rewriting = dict(analysis.rewriting, state="failed", phase="",
                                      error="interrupted")
    check = StyleCheck(draft_id=draft_id, markdown=markdown, analysis=analysis, applied=applied)
    with analysis.lock:
        check.kept = _states(analysis)
    with _checks_lock:
        return _checks.setdefault(draft_id, check)


def _get(draft_id: str) -> StyleCheck:
    with _checks_lock:
        check = _checks.get(draft_id)
    if check is None:
        check = _restore(draft_id)
    if check is None:
        raise StyleError(404, "No style check for this draft. Run one first.")
    return check


def forget(draft_id: str) -> None:
    with _checks_lock:
        _checks.pop(draft_id, None)


# -- what the panel reads ------------------------------------------------------------------

def _markdown_span(translation, start: int, end: int) -> list[int] | None:
    """Where the checker's passage [start, end) sits in the Markdown body, for the editor to
    find it."""
    spans = [s for s in translation.spans[max(start, 0):max(end, 0)] if s is not None]
    if start < 0 or not spans:
        return None
    return [spans[0][0], spans[-1][1]]


def payload(check: StyleCheck, current_body: str | None = None) -> dict:
    """The analysis as the checker's own page receives it, with Composer's additions:

    - `markdown_spans`: where each flag and fix sits in the draft's Markdown
    - `stale`: the draft has changed since the check read it, so nothing can be applied
    - `applied`: the check's revision has already been written into the draft
    """
    from batchstyle import markdown

    a = check.analysis
    with a.lock:
        data = a.as_dict()
    tr = markdown.from_markdown(check.markdown)
    spans = {}
    for f in a.fixes:
        spans[f.id] = _markdown_span(tr, f.start, f.end)
    for f in a.flags:
        spans[f.id] = _markdown_span(tr, f.start, f.end) if f.start >= 0 else None
    data["draft_id"] = check.draft_id
    data["markdown_spans"] = spans
    data["stale"] = current_body is not None and current_body != check.markdown
    data["applied"] = check.applied
    return data


def version() -> str:
    """The checker's version, from its pyproject.toml: Composer pins the submodule to the tag
    `v<version>` (`make style-update TAG=...`)."""
    from importlib.metadata import PackageNotFoundError
    from importlib.metadata import version as package_version

    try:
        return package_version("batchstyle")
    except PackageNotFoundError:
        return "unknown"


# -- publications --------------------------------------------------------------------------

NO_PUBLICATION = "Choose a publication for this draft to check its style."
OTHER_PUBLICATION = ("Style checks need a publication with a house style, and this draft is "
                     "set to Other.")


def _has_guide(pid: str) -> bool:
    from batchstyle import profiles

    return profiles.load(pid).guide() is not None


def publications() -> list[dict]:
    """Each publication a draft can be for, and whether the checker can check it here: it can
    when it has a profile for it and that profile's guide is on this machine. Other never has
    style checks."""
    from batchstyle import profiles

    from ..schemas import PUBLICATION_NAMES

    have = set(profiles.available())
    return [{"id": pid, "name": name, "checkable": pid in have and _has_guide(pid)}
            for pid, name in PUBLICATION_NAMES.items()]


def profile_for(publication: str | None) -> str:
    """The checker's profile for a draft's publication, or a StyleError saying why there is
    none. Never The Batch by default: copy read against the wrong guide gets "fixed" wrongly."""
    from batchstyle import profiles

    from ..schemas import PUBLICATION_NAMES

    if not publication:
        raise StyleError(400, NO_PUBLICATION)
    if publication == "other":
        raise StyleError(400, OTHER_PUBLICATION)
    name = PUBLICATION_NAMES.get(publication, publication)
    if publication not in profiles.available():
        raise StyleError(400, "The style checker can't check %s yet: its style guide hasn't "
                              "been written down." % name)
    if not _has_guide(publication):
        # Never read against another publication's guide, and never half-checked: the
        # mechanical fixes alone would look like a passed check
        raise StyleError(400, "The %s style guide isn't on this machine, so its drafts can't "
                              "be style-checked here." % name)
    return publication


def plans() -> dict:
    """The model choices, which can run here, and the default; which guide is in use; the
    publications; and the checker's version."""
    _configure()
    from batchstyle import llm
    from batchstyle.guide import default_guide

    guide = default_guide()
    return {
        "publications": publications(),
        "plans": [p.as_dict() for p in llm.plans()],
        "default": llm.plan().id,
        "guide": {"name": os.path.basename(guide.path), "bundled": guide.is_bundled,
                  "entries": len(guide.entries)},
        "version": version(),
    }


# -- running a check -----------------------------------------------------------------------

def _resumable(check: StyleCheck, body: str, plan: str | None, use_model: bool,
               profile: str) -> bool:
    """Whether a new check of `body` would only repeat this one: same Markdown and
    publication, not yet applied, run the same way, and finished without a pass failing or
    being cut off."""
    a = check.analysis
    with a.lock:
        plan_id = getattr(a.plan, "id", a.plan)
        return (
            check.markdown == body
            and getattr(a, "profile", "the-batch") == profile
            and not check.applied
            and a.reading.get("state") != "failed"
            and not a.pass_errors
            and bool(a.model_used) == use_model
            and (not plan or plan == plan_id)
        )


def start(draft_id: str, body: str, publication: str | None, plan: str | None = None,
          use_model: bool = True, fresh: bool = False) -> StyleCheck:
    """Read the draft against its publication's guide. Returns once the mechanical fixes are
    made; the reading passes go on in the background. If the draft hasn't changed since its
    last check for the same publication, that check is returned instead, with the writer's
    decisions on it, unless `fresh`. A draft with no checkable publication is refused."""
    profile = profile_for(publication)
    _configure()
    from batchstyle import jobs, llm, markdown

    if not fresh:
        try:
            last = _get(draft_id)
        except StyleError:
            last = None
        if last is not None and _resumable(last, body, plan, use_model, profile):
            return last

    text = markdown.from_markdown(body).text
    if not text.strip():
        raise StyleError(400, "The draft is empty.")
    holder: dict[str, StyleCheck] = {}

    def read_done(done) -> None:
        # The passes can't hand in before `begin` returns, but look the check up if they do
        check = holder.get("check")
        if check is None:
            with _checks_lock:
                check = _checks.get(draft_id)
        if check is not None and check.analysis is done:
            _save(check)

    try:
        analysis = jobs.begin(text, use_model=use_model, plan=plan or None, on_done=read_done,
                              profile=profile)
    except llm.LLMUnavailable as exc:
        raise StyleError(400, str(exc)) from exc
    check = StyleCheck(draft_id=draft_id, markdown=body, analysis=analysis)
    holder["check"] = check
    with _checks_lock:
        _checks[draft_id] = check
    _save(check)
    return check


def get(draft_id: str) -> StyleCheck:
    return _get(draft_id)


def reading(check: StyleCheck) -> bool:
    """Whether background work is still going: a pass is running, or one has handed in and
    its result isn't saved yet."""
    a = check.analysis
    with a.lock:
        live = _states(a)
    return "running" in live or "running" in check.kept


async def follow(check: StyleCheck, interval: float = 0.5):
    """Yield (event, payload) as the check fills in: "started" at once, "progress" whenever the
    background work moves, and "done" when it has finished."""
    yield "started", payload(check)
    seen = check.analysis.version
    while reading(check):
        await asyncio.sleep(interval)
        version = check.analysis.version
        if version != seen:
            seen = version
            a = check.analysis
            with a.lock:
                progress = {"reading": dict(a.reading), "rewriting": dict(a.rewriting),
                            "version": a.version}
            yield "progress", progress
    yield "done", payload(check)


# -- decisions -----------------------------------------------------------------------------

def _guard(check: StyleCheck) -> None:
    if check.applied:
        raise StyleError(409, "This check's changes are already in the draft. Run a new check.")


def decide(draft_id: str, flag_id: str, action: str, text: str | None = None,
           complaint: str | None = None) -> StyleCheck:
    from batchstyle import session

    check = _get(draft_id)
    _guard(check)
    with check.analysis.lock:
        try:
            session.decide(check.analysis, flag_id, action, text=text, complaint=complaint)
        except session.Refused as refused:
            raise StyleError(refused.status, refused.message) from refused
    _save(check)
    return check


def revert_fix(draft_id: str, fix_id: str, reverted: bool) -> StyleCheck:
    from batchstyle import session

    check = _get(draft_id)
    _guard(check)
    with check.analysis.lock:
        try:
            session.revert_fix(check.analysis, fix_id, reverted)
        except session.Refused as refused:
            raise StyleError(refused.status, refused.message) from refused
    _save(check)
    return check


def rewrite_sections(draft_id: str) -> StyleCheck:
    """For a research summary: rewrite the sections so they accord with each other. Each
    rewritten section comes back as a flag to decide."""
    from batchstyle import jobs

    check = _get(draft_id)
    _guard(check)
    with check.analysis.lock:
        why_not = jobs.can_rewrite(check.analysis)
        if why_not:
            status = 409 if ("still out" in why_not or "already" in why_not) else 400
            raise StyleError(status, why_not)
        jobs.begin_rewrite(check.analysis, on_done=lambda _a: _save(check))
    _save(check)
    return check


def revision(draft_id: str, current_body: str) -> tuple[str, list[dict]]:
    """The draft's body with the check's accepted changes and fixes made, and the changes that
    could not be written into the Markdown, for the writer to make by hand.

    Refused if the draft has changed since the check read it, or while the check is still
    reading (its findings are not all in yet).
    """
    from batchstyle import markdown

    check = _get(draft_id)
    _guard(check)
    if current_body != check.markdown:
        raise StyleError(409, "The draft has changed since it was checked, so the check's "
                              "positions no longer fit it. Run the check again.")
    if reading(check):
        raise StyleError(409, "The check is still reading the draft. Apply once it has "
                              "finished.")
    a = check.analysis
    with a.lock:
        original, revised = a.original, a.revised
    body, refused = markdown.revise(check.markdown, original, revised)
    left = [{"start": s, "end": e, "was": original[s:e], "now": t} for s, e, t in refused]
    return body, left


def mark_applied(draft_id: str) -> None:
    check = _get(draft_id)
    check.applied = True
    _save(check)


# -- how each rule fares -------------------------------------------------------------------

def rule_stats(publication: str = "the-batch") -> dict:
    """From the checker's dismissal record in Composer's style/ folder: per rule, flags shown,
    approved, edited, and dismissed in one publication's drafts, over all time and the last 30
    days."""
    _configure()
    from batchstyle import memory

    profile = profile_for(publication)
    return {"rules": memory.stats(profile), "threshold": memory.THRESHOLD,
            "publication": profile}


def summary(draft) -> dict:
    """Where the draft's style check stands, for the Ready tab: `status` is one of
    no_publication, not_applicable (Other), no_profile (no guide written yet), no_guide (its
    guide isn't on this machine), never, stale, or current, with the open flags and a sentence
    for the writer."""
    try:
        profile = profile_for(draft.publication)
    except StyleError as e:
        from batchstyle import profiles

        status = ("no_publication" if not draft.publication
                  else "not_applicable" if draft.publication == "other"
                  else "no_guide" if draft.publication in profiles.available()
                  else "no_profile")
        return {"status": status, "open": 0, "reason": e.message}
    try:
        check = _get(draft.id)
    except StyleError:
        check = None
    a = check.analysis if check else None
    if a is None or getattr(a, "profile", "the-batch") != profile or check.applied:
        return {"status": "never", "open": 0, "reason": "Style not checked."}
    with a.lock:
        open_flags = sum(1 for f in a.flags if a.decisions.is_open(f.id))
        running = a.reading.get("state") == "running"
    if check.markdown != draft.body:
        return {"status": "stale", "open": open_flags,
                "reason": "Style check is out of date: the draft has changed since."}
    return {"status": "current", "open": open_flags, "running": running,
            "reason": "" if not open_flags else
            f"{open_flags} style flag{'' if open_flags == 1 else 's'} still open."}


# -- the guides, backed up to the cloud --------------------------------------------------------
#
# The guides live in the style repository (vendor/style/guides/), which the checker reads first
# on the Mac and in the cloud alike; ~/Documents is a fallback. The local instance's sync still
# sends each guide it reads to the cloud whenever it changes (services/sync.push_guides), and the
# cloud keeps it on its volume, where the checker looks for it by name (batchstyle guide.store)
# when the repository has no copy.


def _digest(content: bytes) -> str:
    import hashlib

    return hashlib.sha256(content).hexdigest()


def local_guides() -> list[dict]:
    """The guides on this machine the cloud should have: name, path, and a digest of the
    content."""
    _configure()
    from batchstyle import profiles

    out = []
    for g in profiles.local_guides():
        try:
            with open(g["path"], "rb") as fh:
                out.append({**g, "sha256": _digest(fh.read())})
        except OSError:
            continue
    return out


def stored_guides() -> dict[str, str]:
    """The guides kept on this machine's volume, by name, with digests."""
    _configure()
    from batchstyle import guide

    folder = os.path.dirname(guide.stored_path("x.md"))
    out = {}
    for name in sorted(os.listdir(folder)):
        if name.endswith(".md"):
            with open(os.path.join(folder, name), "rb") as fh:
                out[name] = _digest(fh.read())
    return out


def store_guide(name: str, content: bytes) -> dict:
    """Keep a guide sent from the Mac. Refused (400) for a name the checker doesn't read a guide
    from, or a file that doesn't read as a guide; the last copy stays."""
    _configure()
    from batchstyle import guide, profiles

    profiles.reset()
    try:
        guide.store(name, content)
    except guide.GuideRejected as e:
        raise StyleError(400, str(e)) from e
    return {"name": name, "sha256": _digest(content)}
