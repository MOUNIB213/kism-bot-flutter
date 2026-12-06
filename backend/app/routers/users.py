"""Users router. Role assignment is admin-only — a student can never
self-promote (see tests/test_authz.py)."""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser, get_current_user
from ..database import get_db
from ..models import User, UserIdentity, UserRole
from ..outbox import publish
from ..rbac import require_admin, require_service
from ..repositories import get_user_or_404
from ..schemas import BotUserUpsert, RoleAssign, TelegramProfileCreate, UserCreate, UserOut, UserUpdate
from ..services import log_audit

router = APIRouter(prefix="/users", tags=["users"])


def _to_out(user: User) -> UserOut:
    out = UserOut.model_validate(user)
    out.roles = [r.role for r in user.roles]
    return out


def _apply_user_update(user: User, fields: dict, *, is_admin: bool) -> None:
    """Shared self-edit rules for PATCH /users/{user_id} and PATCH
    /users/me: anyone may edit real_name/stream/subject; only an admin
    may change status (a user editing themself may not)."""
    if fields.get("status") is not None and not is_admin:
        raise HTTPException(status_code=403, detail="Only an admin can change status")
    for field, value in fields.items():
        setattr(user, field, value)


@router.get("", response_model=list[UserOut])
def list_users(
    db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)
):
    return [_to_out(u) for u in db.query(User).filter(User.deleted_at.is_(None)).all()]


@router.get("/me", response_model=UserOut)
def get_me(current: CurrentUser = Depends(get_current_user)):
    return _to_out(current.user)


@router.patch("/me", response_model=UserOut)
def update_me(
    body: UserUpdate,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(get_current_user),
):
    """PATCH /users/me (Flutter backendUpdateOwnProfile): the caller
    edits their own profile. Same self-edit rules as PATCH
    /users/{user_id} — status changes are admin-only. Accepts the
    client's camelCase field names (realName) as well as snake_case."""
    fields = body.model_dump(exclude_unset=True)
    _apply_user_update(current.user, fields, is_admin=current.has_role("admin"))
    publish(
        db,
        aggregate_type="user",
        aggregate_id=current.user.id,
        event_type="user.updated",
        # The projection is the app's profile source, so the changed
        # fields must ride along — a bare {id, status} left the
        # Firestore users doc showing the stale name/stream/subject.
        payload={
            "id": current.user.id,
            "status": current.user.status,
            **({"real_name": current.user.real_name} if fields.get("real_name") else {}),
            **({"stream": current.user.stream} if fields.get("stream") is not None else {}),
            **({"subject": current.user.subject} if fields.get("subject") is not None else {}),
        },
    )
    db.commit()
    db.refresh(current.user)
    return _to_out(current.user)


@router.post("/me/telegram-profile", response_model=UserOut)
def link_telegram_profile(
    body: TelegramProfileCreate,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(get_current_user),
):
    """POST /users/me/telegram-profile (Flutter
    backendEnsureTelegramProfile): links the caller's Telegram identity
    and fills in their profile. 409 when that Telegram id is already
    linked to another user. The requested ``role`` is applied only when
    the caller already holds it (or is an admin) — a student can never
    self-promote by claiming a role here; role grants still go through
    admin approval.
    """
    if body.telegram_id is not None:
        identity = (
            db.query(UserIdentity)
            .filter_by(provider="telegram", provider_user_id=str(body.telegram_id))
            .first()
        )
        if identity is not None and identity.user_id != current.id:
            raise HTTPException(
                status_code=409, detail="Telegram account already linked to another user"
            )
        if identity is None:
            db.add(
                UserIdentity(
                    user_id=current.id,
                    provider="telegram",
                    provider_user_id=str(body.telegram_id),
                )
            )
    user = current.user
    if body.real_name:
        user.real_name = body.real_name
    if body.stream is not None:
        user.stream = body.stream
    if body.subject is not None:
        user.subject = body.subject
    if body.role and (body.role in current.roles or current.has_role("admin")):
        if not any(r.role == body.role for r in user.roles):
            db.add(UserRole(user_id=user.id, role=body.role))
    publish(
        db,
        aggregate_type="user",
        aggregate_id=user.id,
        event_type="user.updated",
        # The projection is the app's profile source, so the changed
        # fields must ride along — a bare {id, status} left the
        # Firestore users doc showing the stale name/stream/subject.
        payload={
            "id": user.id,
            "status": user.status,
            **({"real_name": user.real_name} if body.real_name else {}),
            **({"stream": user.stream} if body.stream is not None else {}),
            **({"subject": user.subject} if body.subject is not None else {}),
        },
    )
    db.commit()
    db.refresh(user)
    return _to_out(user)


@router.put("/{telegram_id}", response_model=UserOut)
def bot_upsert_user(
    telegram_id: int,
    body: BotUserUpsert,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_service),
):
    """PUT /users/{telegram_id} — SERVICE TOKEN ONLY. The Telegram bot
    mirrors its SQLite user row (upsert by Telegram numeric id — this
    path param is NOT the internal user id). A new user is created with
    the bot's role (default student) when no ``telegram`` identity
    matches; otherwise only the provided fields are updated and the
    role is synced to the bot's single role. Every write publishes a
    user outbox event.
    """
    if body.telegram_id is not None and body.telegram_id != telegram_id:
        raise HTTPException(status_code=400, detail="telegram_id in body does not match path")
    identity = (
        db.query(UserIdentity)
        .filter_by(provider="telegram", provider_user_id=str(telegram_id))
        .first()
    )
    if identity is None:
        user = User(
            real_name=body.real_name or "",
            username=body.username or None,
            stream=body.stream or None,
            subject=body.subject or None,
            status="banned" if body.is_banned else "ok",
            is_banned=bool(body.is_banned),
        )
        db.add(user)
        db.flush()
        db.add(UserIdentity(user_id=user.id, provider="telegram", provider_user_id=str(telegram_id)))
        db.add(UserRole(user_id=user.id, role=body.role or "student"))
        publish(
            db, aggregate_type="user", aggregate_id=user.id, event_type="user.created",
            payload={"id": user.id, "real_name": user.real_name, "role": body.role or "student",
                     "telegram_id": telegram_id},
        )
        log_audit(db, actor_id=current.id, action="user.bot_upsert", entity_type="user", entity_id=user.id,
                  details={"telegram_id": telegram_id})
        db.commit()
        db.refresh(user)
        return _to_out(user)
    user = identity.user
    if body.username is not None:
        user.username = body.username or None
    if body.real_name is not None:
        user.real_name = body.real_name
    if body.stream is not None:
        user.stream = body.stream or None
    if body.subject is not None:
        user.subject = body.subject or None
    if body.is_banned is not None:
        user.is_banned = body.is_banned
        user.status = "banned" if body.is_banned else ("ok" if user.status == "banned" else user.status)
    if body.role:
        db.query(UserRole).filter_by(user_id=user.id).delete()
        db.add(UserRole(user_id=user.id, role=body.role))
    publish(
        db, aggregate_type="user", aggregate_id=user.id, event_type="user.updated",
        payload={"id": user.id, "status": user.status, "telegram_id": telegram_id},
    )
    db.commit()
    db.refresh(user)
    return _to_out(user)


@router.get("/{user_id}", response_model=UserOut)
def get_user(
    user_id: int,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(get_current_user),
):
    if user_id != current.id and not current.has_role("admin"):
        raise HTTPException(status_code=403, detail="Cannot view another user")
    return _to_out(get_user_or_404(db, user_id))


@router.post("", response_model=UserOut, status_code=201)
def create_user(
    body: UserCreate,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_admin),
):
    if body.email and db.query(User).filter_by(email=body.email).first():
        raise HTTPException(status_code=409, detail="Email already exists")
    user = User(
        email=body.email,
        real_name=body.real_name,
        username=body.username,
        stream=body.stream,
        subject=body.subject,
        status="pending",
    )
    db.add(user)
    db.flush()
    db.add(UserRole(user_id=user.id, role=body.role))
    publish(
        db,
        aggregate_type="user",
        aggregate_id=user.id,
        event_type="user.created",
        payload={"id": user.id, "email": user.email, "real_name": user.real_name, "role": body.role},
    )
    log_audit(db, actor_id=current.id, action="user.create", entity_type="user", entity_id=user.id)
    db.commit()
    db.refresh(user)
    return _to_out(user)


@router.patch("/{user_id}", response_model=UserOut)
def update_user(
    user_id: int,
    body: UserUpdate,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(get_current_user),
):
    if user_id != current.id and not current.has_role("admin"):
        raise HTTPException(status_code=403, detail="Cannot edit another user")
    user = get_user_or_404(db, user_id)
    # Same self-edit rules as PATCH /users/me (see _apply_user_update).
    fields = body.model_dump(exclude_unset=True)
    _apply_user_update(user, fields, is_admin=current.has_role("admin"))
    publish(
        db,
        aggregate_type="user",
        aggregate_id=user.id,
        event_type="user.updated",
        # Same projection reason as PATCH /users/me: the changed fields
        # must ride along or the Firestore users doc goes stale.
        payload={
            "id": user.id,
            "status": user.status,
            **({"real_name": user.real_name} if fields.get("real_name") else {}),
            **({"stream": user.stream} if fields.get("stream") is not None else {}),
            **({"subject": user.subject} if fields.get("subject") is not None else {}),
        },
    )
    db.commit()
    db.refresh(user)
    return _to_out(user)


@router.post("/{user_id}/roles", response_model=UserOut)
def assign_role(
    user_id: int,
    body: RoleAssign,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_admin),
):
    """Admin-only role assignment. This is the ONLY way a role is granted."""
    user = get_user_or_404(db, user_id)
    if not any(r.role == body.role for r in user.roles):
        db.add(UserRole(user_id=user.id, role=body.role))
    log_audit(
        db, actor_id=current.id, action="user.role.assign",
        entity_type="user", entity_id=user.id, details={"role": body.role},
    )
    db.commit()
    db.refresh(user)
    return _to_out(user)


@router.delete("/{user_id}", status_code=204)
def delete_user(
    user_id: int,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_admin),
):
    from datetime import datetime, timezone

    user = get_user_or_404(db, user_id)
    user.deleted_at = datetime.now(timezone.utc)
    publish(
        db,
        aggregate_type="user",
        aggregate_id=user.id,
        event_type="user.deleted",
        payload={"id": user.id},
    )
    db.commit()
    return None
