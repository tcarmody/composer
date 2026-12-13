"""Write guards for an instance whose notes, drafts, or collections are read-only.

The cloud instance receives the Mac's notes, drafts, and collections through sync, which
replaces its copies wholesale, so anything edited there would be overwritten by the next sync.
With `READ_ONLY_ENTITIES` set, the routes that change those entities answer 409 with a sentence
saying where to edit instead. Reading, searching, fact-checking, and AI Assist still work: they
change nothing. Sync's own apply route writes as before.
"""

from fastapi import Depends, HTTPException

from .config import config

ENTITIES = ("note", "draft", "collection")

_PLURAL = {"note": "Notes", "draft": "Drafts", "collection": "Collections"}


def read_only_entities() -> list[str]:
    """The entities this instance refuses to change, in a fixed order."""
    return [e for e in ENTITIES if e in config.READ_ONLY_ENTITIES]


def refusal(entity: str) -> str:
    return (f"{_PLURAL[entity]} are read-only on this copy of Composer. Edit them in Composer "
            f"on your Mac; the changes sync here.")


def writable(*entities: str):
    """A route dependency: 409 if any of `entities` is read-only here."""

    def check() -> None:
        for entity in entities:
            if entity in config.READ_ONLY_ENTITIES:
                raise HTTPException(status_code=409, detail=refusal(entity))

    return Depends(check)
