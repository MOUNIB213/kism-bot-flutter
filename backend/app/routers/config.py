"""App config router — key-value configuration projected to Firestore.

- ``POST /config/channels`` (admin or service principal): the Flutter
  app's channel bindings ``{publicTitle, publicInvite, teachersTitle,
  teachersInvite}``, stored under key ``"channels"`` (merged, so
  unknown fields survive) and projected to Firestore ``config/channels``.
- ``GET /config/channels``: the stored value (``{}`` when unset).
- ``PUT /channels/{key}`` (service token only): the Telegram bot's
  channel mirror — one channel binding per key, e.g.
  ``{chat_id, invite_link}``.
"""

from __future__ import annotations

import re
from typing import Any

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser, get_current_user
from ..database import get_db
from ..models import AppConfig
from ..outbox import publish
from ..rbac import require_admin, require_service
from ..schemas import ChannelsConfig

router = APIRouter(prefix="/config", tags=["config"])
channels_router = APIRouter(prefix="/channels", tags=["channels"])

_KEY_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,99}$")


def _upsert_config(db: Session, key: str, value: dict, *, merge: bool) -> AppConfig:
    row = db.query(AppConfig).filter_by(key=key).first()
    if row is None:
        row = AppConfig(key=key, value=dict(value))
        db.add(row)
        db.flush()
    else:
        row.value = {**(row.value or {}), **value} if merge else dict(value)
    # _doc_id: the worker projects this event to Firestore document
    # ``config/<key>`` (not ``config/<row id>``) — the app reads the
    # document by key (e.g. config/channels). The value's fields are
    # flattened into the payload so the Firestore document carries
    # them at top level, exactly as the app reads them.
    publish(
        db, aggregate_type="config", aggregate_id=row.id,
        event_type="config.upserted",
        payload={"key": key, **(row.value or {}), "_doc_id": key},
    )
    db.commit()
    db.refresh(row)
    return row


@router.post("/channels")
def save_channels(body: ChannelsConfig, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    fields = body.model_dump(exclude_unset=True, by_alias=True)
    row = _upsert_config(db, "channels", fields, merge=True)
    return {"key": "channels", "value": row.value}


@router.get("/channels")
def get_channels(db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    row = db.query(AppConfig).filter_by(key="channels").first()
    return {"key": "channels", "value": row.value if row is not None else {}}


@channels_router.put("/{key}")
def update_channel(key: str, body: dict[str, Any], db: Session = Depends(get_db), current: CurrentUser = Depends(require_service)):
    if not _KEY_RE.match(key):
        raise HTTPException(status_code=422, detail="Invalid channel key")
    value = {k: v for k, v in body.items() if k != "key"}
    row = _upsert_config(db, key, value, merge=False)
    return {"key": key, "value": row.value}
