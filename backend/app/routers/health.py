"""Health router — also the Render health-check endpoint."""

from __future__ import annotations

from fastapi import APIRouter

from ..auth import firebase_configured
from ..config import get_settings
from ..schemas import HealthOut

router = APIRouter(tags=["health"])

# Mounted under /api/v1 in main.py so the Flutter app's
# checkBackendHealth (GET /api/v1/health) and the bot client resolve.
v1_router = APIRouter(tags=["health"])


@v1_router.get("/health", response_model=HealthOut)
def v1_health():
    return health()


@router.get("/health", response_model=HealthOut)
def health():
    settings = get_settings()
    return HealthOut(
        status="ok",
        app_env=settings.app_env,
        firebase_configured=firebase_configured(),
        database="sqlite" if settings.database_url.startswith("sqlite") else "postgresql",
    )


@router.get("/api/health", response_model=HealthOut)
def api_health():
    """Same as /health; kept because Render's existing healthCheckPath is /api/health."""
    return health()
