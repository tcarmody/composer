"""
Composer API Server.
"""

import asyncio
import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from .config import config, state
from .database import Database
from .repositories import (
    ChunksRepository,
    CollectionsRepository,
    DraftsRepository,
    ItemRepository,
    NotesRepository,
)
from .routes import (
    admin_router,
    chat_router,
    collections_router,
    drafts_router,
    google_router,
    health_router,
    ingest_router,
    items_router,
    notes_router,
    search_router,
    settings_router,
    style_router,
    sync_router,
)
from .services.sync import sync_worker

logging.basicConfig(
    level=getattr(logging, config.LOG_LEVEL, logging.INFO),
    format="%(asctime)s %(levelname)s %(name)s: %(message)s",
)
logger = logging.getLogger(__name__)


PRUNE_INTERVAL_SECONDS = 24 * 60 * 60


async def prune_revisions_daily() -> None:
    """Thin old draft revisions at startup and once a day after (see
    DraftsRepository.prune_revisions)."""
    while True:
        try:
            removed = await asyncio.to_thread(state.drafts.prune_revisions)
            if removed:
                logger.info("Pruned %d old draft revisions", removed)
        except Exception:
            logger.exception("Pruning draft revisions failed")
        await asyncio.sleep(PRUNE_INTERVAL_SECONDS)


@asynccontextmanager
async def lifespan(app: FastAPI):
    if state.db is None:
        state.db = Database(
            config.DB_PATH, track_sync=bool(config.SYNC_TARGET_URL)
        )
        state.items = ItemRepository(state.db)
        state.notes = NotesRepository(state.db)
        state.collections = CollectionsRepository(state.db)
        state.drafts = DraftsRepository(state.db)
        state.chunks = ChunksRepository(state.db)
        logger.info(
            "Database ready at %s (schema v%d)", config.DB_PATH, state.db.version()
        )
    sync_task: asyncio.Task | None = None
    if config.SYNC_TARGET_URL:
        sync_task = asyncio.create_task(sync_worker())
    prune_task = asyncio.create_task(prune_revisions_daily())
    try:
        yield
    finally:
        prune_task.cancel()
        if sync_task is not None:
            sync_task.cancel()


app = FastAPI(
    title="Composer API",
    version="0.1.0",
    lifespan=lifespan,
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=config.CORS_ORIGINS,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(health_router)
app.include_router(ingest_router)
app.include_router(sync_router)
app.include_router(items_router)
app.include_router(notes_router)
app.include_router(drafts_router)
app.include_router(style_router)
app.include_router(collections_router)
app.include_router(admin_router)
app.include_router(search_router)
app.include_router(chat_router)
app.include_router(settings_router)
app.include_router(google_router)
