"""KISM Ecosystem backend — FastAPI application factory."""

from __future__ import annotations

import logging

from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from slowapi import _rate_limit_exceeded_handler
from slowapi.errors import RateLimitExceeded

from .auth import init_firebase
from .config import get_settings
from .middleware import RequestIdMiddleware, limiter, register_error_handlers
from .routers import admin, auth, chats, classes_subjects, config, conversations_notifications, files, grades, health, lessons_announcements, streams, students_teachers, users

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")


def create_app() -> FastAPI:
    settings = get_settings()

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        # Firebase is optional: logs a warning and continues degraded when
        # no service account is configured (see auth.py).
        init_firebase()
        yield

    app = FastAPI(title="KISM Ecosystem Backend", version="4.0.0", lifespan=lifespan)
    app.state.limiter = limiter
    app.add_exception_handler(RateLimitExceeded, _rate_limit_exceeded_handler)
    app.add_middleware(RequestIdMiddleware)
    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_origins,
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
    )
    register_error_handlers(app)
    # Health stays reachable at root (/health, /api/health) for Render
    # and legacy probes, and under /api/v1/health for the Flutter app
    # (checkBackendHealth) and the bot client.
    app.include_router(health.router)
    app.include_router(health.v1_router, prefix="/api/v1")
    # Every business router lives under /api/v1 — that is the contract
    # the Flutter app (api_service.dart _backendUri) and the Telegram
    # bot client (kism_bot_client.py) call. Nothing business is
    # mounted at root: a root business path would 404 the clients.
    v1 = "/api/v1"
    app.include_router(auth.router, prefix=v1)
    app.include_router(users.router, prefix=v1)
    app.include_router(students_teachers.students_router, prefix=v1)
    app.include_router(students_teachers.teachers_router, prefix=v1)
    app.include_router(classes_subjects.classes_router, prefix=v1)
    app.include_router(classes_subjects.subjects_router, prefix=v1)
    app.include_router(grades.router, prefix=v1)
    app.include_router(lessons_announcements.lessons_router, prefix=v1)
    app.include_router(lessons_announcements.announcements_router, prefix=v1)
    app.include_router(files.router, prefix=v1)
    app.include_router(conversations_notifications.conversations_router, prefix=v1)
    app.include_router(conversations_notifications.notifications_router, prefix=v1)
    app.include_router(chats.router, prefix=v1)
    app.include_router(streams.router, prefix=v1)
    app.include_router(config.router, prefix=v1)
    app.include_router(config.channels_router, prefix=v1)
    app.include_router(admin.router, prefix=v1)

    return app


app = create_app()
