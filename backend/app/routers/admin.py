"""Admin router: audit logs, outbox/sync monitoring, user approval."""

from __future__ import annotations

from datetime import datetime

from fastapi import APIRouter, Depends
from sqlalchemy import func
from sqlalchemy.orm import Session

from ..auth import CurrentUser
from ..database import get_db
from ..models import AuditLog, OutboxEvent, SyncStatus, UserRole
from ..outbox import publish
from ..rbac import require_admin
from ..repositories import get_user_or_404
from ..schemas import AdminUserPatch, ApproveUser, UserOut
from .users import _to_out

router = APIRouter(prefix="/admin", tags=["admin"])


@router.get("/audit-logs")
def list_audit_logs(limit: int = 100, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    rows = db.query(AuditLog).order_by(AuditLog.created_at.desc()).limit(limit).all()
    return [
        {"id": r.id, "actor_id": r.actor_id, "action": r.action,
         "entity_type": r.entity_type, "entity_id": r.entity_id,
         "details": r.details, "created_at": r.created_at}
        for r in rows
    ]


@router.get("/sync-status")
def sync_status(db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    """Monitoring: pending/succeeded/failed counts + oldest pending age."""
    counts = {
        row[0]: row[1]
        for row in db.query(OutboxEvent.status, func.count()).group_by(OutboxEvent.status).all()
    }
    oldest = (
        db.query(func.min(OutboxEvent.created_at))
        .filter(OutboxEvent.status == "pending")
        .scalar()
    )
    oldest_age_seconds = (
        (datetime.now(oldest.tzinfo) - oldest).total_seconds() if oldest else None
    )
    last_success = (
        db.query(func.max(OutboxEvent.processed_at))
        .filter(OutboxEvent.status == "succeeded")
        .scalar()
    )
    targets = [
        {"target": s.target, "last_success_at": s.last_success_at,
         "pending_count": s.pending_count, "succeeded_count": s.succeeded_count,
         "failed_count": s.failed_count, "last_error": s.last_error}
        for s in db.query(SyncStatus).all()
    ]
    return {
        "counts": counts,
        "oldest_pending_created_at": oldest,
        "oldest_pending_age_seconds": oldest_age_seconds,
        "last_successful_sync": last_success,
        "targets": targets,
    }


@router.post("/users/{user_id}/approve")
def approve_user(
    user_id: int,
    body: ApproveUser | None = None,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_admin),
):
    """Approve a pending user. The Flutter client may pass
    {role?, stream?, subject?} together with the approval — they are
    applied in the same transaction as the status change."""
    user = get_user_or_404(db, user_id)
    user.status = "ok"
    if body is not None:
        if body.role and not any(r.role == body.role for r in user.roles):
            db.add(UserRole(user_id=user.id, role=body.role))
        if body.stream is not None:
            user.stream = body.stream
        if body.subject is not None:
            user.subject = body.subject
    publish(
        db, aggregate_type="user", aggregate_id=user.id, event_type="user.updated",
        payload={"id": user.id, "status": user.status},
    )
    db.commit()
    return {"id": user.id, "status": user.status}


@router.post("/users/{user_id}/reject")
def reject_user(user_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    user = get_user_or_404(db, user_id)
    user.status = "rejected"
    publish(
        db, aggregate_type="user", aggregate_id=user.id, event_type="user.updated",
        payload={"id": user.id, "status": user.status},
    )
    db.commit()
    return {"id": user.id, "status": user.status}


@router.post("/users/{user_id}/ban")
def ban_user(user_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    user = get_user_or_404(db, user_id)
    user.status = "banned"
    user.is_banned = True
    publish(
        db, aggregate_type="user", aggregate_id=user.id, event_type="user.updated",
        payload={"id": user.id, "status": user.status},
    )
    db.commit()
    return {"id": user.id, "status": user.status}


@router.post("/users/{user_id}/unban")
def unban_user(user_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    user = get_user_or_404(db, user_id)
    user.status = "ok"
    user.is_banned = False
    publish(
        db, aggregate_type="user", aggregate_id=user.id, event_type="user.updated",
        payload={"id": user.id, "status": user.status},
    )
    db.commit()
    return {"id": user.id, "status": user.status}


@router.patch("/users/{user_id}", response_model=UserOut)
def update_user_admin(
    user_id: int,
    body: AdminUserPatch,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_admin),
):
    """Admin user edit (Flutter backendUpdateUser): {role?, subject?,
    stream?, status?}. Same update logic as PATCH /users/{user_id},
    plus role assignment — admin-only either way."""
    user = get_user_or_404(db, user_id)
    updates = body.model_dump(exclude_unset=True)
    role = updates.pop("role", None)
    for field, value in updates.items():
        setattr(user, field, value)
    if role and not any(r.role == role for r in user.roles):
        db.add(UserRole(user_id=user.id, role=role))
    publish(
        db, aggregate_type="user", aggregate_id=user.id, event_type="user.updated",
        payload={"id": user.id, "status": user.status},
    )
    db.commit()
    db.refresh(user)
    return _to_out(user)
