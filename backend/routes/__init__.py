"""API route modules."""

from .admin import router as admin_router
from .chat import router as chat_router
from .collections import router as collections_router
from .drafts import router as drafts_router
from .google import router as google_router
from .health import router as health_router
from .ingest import router as ingest_router
from .items import router as items_router
from .notes import router as notes_router
from .search import router as search_router
from .settings import router as settings_router
from .style import router as style_router
from .sync import router as sync_router

__all__ = [
    "admin_router",
    "chat_router",
    "collections_router",
    "drafts_router",
    "google_router",
    "health_router",
    "ingest_router",
    "items_router",
    "notes_router",
    "search_router",
    "settings_router",
    "style_router",
    "sync_router",
]
