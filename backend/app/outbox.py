"""Transactional outbox.

Rule: a domain change and its outbox event are written in ONE database
transaction. If either fails, both roll back — a change can never be
created without its event, and an event can never exist without its
change.

Idempotency: a caller-supplied ``idempotency_key`` is stable (e.g.
``grade:42:created``) — the unique constraint on that column means a
replay of the same key is a no-op (IntegrityError is swallowed).
When NO key is supplied, a fresh unique key is generated per publish
(``<aggregate>:<id>:<event>:v<version>:<uuid>``): two distinct updates
of one aggregate must NEVER collide, or the second update would be
silently swallowed as a "duplicate". Genuine replays must therefore
pass an explicit key (the read-receipts endpoint in routers/chats.py
does exactly this); the default key dedupes nothing by design.
Event versioning: ``event_version`` starts at 1; consumers must ignore
versions they do not understand rather than crash.
"""

from __future__ import annotations

import logging
import uuid

from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from .models import OutboxEvent

logger = logging.getLogger("kism.outbox")


def publish(
    db: Session,
    *,
    aggregate_type: str,
    aggregate_id: int,
    event_type: str,
    payload: dict,
    idempotency_key: str | None = None,
    event_version: int = 1,
) -> OutboxEvent | None:
    """Append an outbox event in the caller's transaction (do NOT commit here).

    Returns None when the idempotency key already exists (duplicate replay).
    With no explicit key every call yields a distinct row: the generated
    default key carries a UUID suffix, so repeated updates of one
    aggregate (same event_type/version) are never swallowed.
    """
    if idempotency_key is not None:
        key = idempotency_key
    else:
        # Gap fix: the old default key
        # "<type>:<id>:<event>:v<version>" collided for every repeat
        # update of one aggregate, dropping the second update as a
        # duplicate. A UUID suffix makes each distinct publish unique.
        key = (
            f"{aggregate_type}:{aggregate_id}:{event_type}:v{event_version}:"
            f"{uuid.uuid4().hex}"
        )
    existing = db.query(OutboxEvent).filter_by(idempotency_key=key).first()
    if existing is not None:
        logger.info("Duplicate outbox event ignored: %s", key)
        return None
    event = OutboxEvent(
        aggregate_type=aggregate_type,
        aggregate_id=aggregate_id,
        event_type=event_type,
        event_version=event_version,
        payload=payload,
        idempotency_key=key,
        status="pending",
    )
    db.add(event)
    try:
        # Savepoint: a race on the unique key rolls back only the event
        # insert, never the caller's domain change.
        with db.begin_nested():
            db.flush()
    except IntegrityError:
        logger.info("Duplicate outbox event ignored (race): %s", key)
        return None
    return event


def publish_and_commit(
    db: Session,
    *,
    aggregate_type: str,
    aggregate_id: int,
    event_type: str,
    payload: dict,
    idempotency_key: str | None = None,
    event_version: int = 1,
) -> OutboxEvent | None:
    """Convenience wrapper: publish + commit in one step."""
    event = publish(
        db,
        aggregate_type=aggregate_type,
        aggregate_id=aggregate_id,
        event_type=event_type,
        payload=payload,
        idempotency_key=idempotency_key,
        event_version=event_version,
    )
    if event is not None:
        db.commit()
    return event
