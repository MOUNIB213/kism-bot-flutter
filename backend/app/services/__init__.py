"""Services: audit logging and file-metadata validation."""

from __future__ import annotations

from sqlalchemy.orm import Session

from ..models import AuditLog

# File metadata rules (v3.1 bot stored Telegram file_ids; the backend
# validates the metadata it receives, never the bytes).
ALLOWED_CATEGORIES = {"shared", "lesson", "correction", "other"}
ALLOWED_MIME_PREFIXES = (
    "application/pdf",
    "image/",
    "video/",
    "audio/",
    "application/msword",
    "application/vnd.",
    "text/",
)
MAX_FILE_SIZE_BYTES = 200 * 1024 * 1024  # 200 MB — Telegram bot API limit


def log_audit(
    db: Session,
    *,
    actor_id: int | None,
    action: str,
    entity_type: str | None = None,
    entity_id: int | None = None,
    details: dict | None = None,
) -> AuditLog:
    entry = AuditLog(
        actor_id=actor_id,
        action=action,
        entity_type=entity_type,
        entity_id=entity_id,
        details=details or {},
    )
    db.add(entry)
    db.flush()
    return entry


def validate_file_metadata(*, file_id: str, category: str, mime_type: str | None, size_bytes: int | None) -> None:
    """Raise ValueError when file metadata is invalid. Never trust the client."""
    from fastapi import HTTPException

    if not file_id or len(file_id) > 255:
        raise HTTPException(status_code=422, detail="file_id is required (max 255 chars)")
    if category not in ALLOWED_CATEGORIES:
        raise HTTPException(
            status_code=422, detail=f"category must be one of {sorted(ALLOWED_CATEGORIES)}"
        )
    if mime_type and not mime_type.startswith(ALLOWED_MIME_PREFIXES):
        raise HTTPException(status_code=422, detail=f"mime_type not allowed: {mime_type}")
    if size_bytes is not None and size_bytes > MAX_FILE_SIZE_BYTES:
        raise HTTPException(
            status_code=422, detail=f"file too large (max {MAX_FILE_SIZE_BYTES} bytes)"
        )
