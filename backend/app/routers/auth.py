"""Auth router: Firebase login + Telegram WebApp login.

Firebase path: client sends a Firebase ID token; the backend verifies it
with firebase-admin (503 when the service account is not configured).
Telegram path: client sends WebApp initData; the backend verifies the
HMAC, then issues a short-lived ``tg_<session_id>`` bearer token backed
by a ``sessions`` row with status=approved.
"""

from __future__ import annotations

import secrets
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session

from ..auth import _load_or_create_user, get_current_user, verify_firebase_token, verify_telegram_init_data
from ..config import get_settings
from ..database import get_db
from ..models import Session as AuthSession
from ..schemas import AuthSessionCreate, TelegramInitData, TokenOut

router = APIRouter(prefix="/auth", tags=["auth"])


@router.post("/firebase", response_model=TokenOut)
def login_firebase(id_token: str, db: Session = Depends(get_db)):
    decoded = verify_firebase_token(id_token)
    firebase_uid = decoded.get("uid")
    if not firebase_uid:
        raise HTTPException(status_code=401, detail="Token has no uid")
    user = _load_or_create_user(db, firebase_uid=firebase_uid, telegram_id=None)
    return TokenOut(
        access_token=id_token,
        user_id=user.id,
        roles=[r.role for r in user.roles],
    )


@router.post("/telegram", response_model=TokenOut)
def login_telegram(body: TelegramInitData, db: Session = Depends(get_db)):
    settings = get_settings()
    if not settings.telegram_bot_token:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Telegram login is not configured (TELEGRAM_BOT_TOKEN missing)",
        )
    try:
        tg_user = verify_telegram_init_data(body.init_data, settings.telegram_bot_token)
    except ValueError as exc:
        raise HTTPException(status_code=401, detail=str(exc)) from exc
    telegram_id = int(tg_user["id"])
    user = _load_or_create_user(db, firebase_uid=None, telegram_id=telegram_id)
    if user.real_name == "":
        user.real_name = tg_user.get("first_name", "") + " " + tg_user.get("last_name", "")
        user.username = tg_user.get("username")
    session_id = secrets.token_hex(16)
    db.add(
        AuthSession(
            session_id=session_id,
            user_id=user.id,
            telegram_id=telegram_id,
            code="webapp",
            status="approved",
            token=f"tg_{session_id}",
            expires_at=datetime.now(timezone.utc) + timedelta(days=7),
        )
    )
    db.commit()
    return TokenOut(
        access_token=f"tg_{session_id}",
        user_id=user.id,
        roles=[r.role for r in user.roles],
    )


@router.post("/telegram/code", response_model=TokenOut)
def login_telegram_code(body: AuthSessionCreate, db: Session = Depends(get_db)):
    """Approve a pending bot login-code session (the v3.1 flow).

    The bot creates a pending session with a 6-digit code; the user types
    the code here and receives a bearer token.
    """
    session = (
        db.query(AuthSession)
        .filter_by(telegram_id=body.telegram_id, code=body.code, status="pending")
        .first()
    )
    if session is None:
        raise HTTPException(status_code=401, detail="Invalid or expired code")
    if session.expires_at and session.expires_at < datetime.now(timezone.utc):
        raise HTTPException(status_code=401, detail="Code expired")
    session.status = "approved"
    session.token = f"tg_{session.session_id}"
    db.commit()
    if session.user_id is None:
        raise HTTPException(status_code=401, detail="Session has no user")
    from ..models import User

    user = db.get(User, session.user_id)
    return TokenOut(
        access_token=session.token,
        user_id=user.id,
        roles=[r.role for r in user.roles],
    )


@router.get("/me")
def me(current=Depends(get_current_user)):
    return {
        "id": current.user.id,
        "email": current.user.email,
        "real_name": current.user.real_name,
        "status": current.user.status,
        "roles": current.roles,
        "auth_method": current.auth_method,
    }
