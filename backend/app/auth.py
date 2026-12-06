"""Authentication.

Two mechanisms, both optional and independently degradable:

1. Firebase ID tokens (Flutter app). Verified with firebase-admin when a
   service account is configured (FIREBASE_PROJECT_ID plus
   FIREBASE_SERVICE_ACCOUNT_JSON or FIREBASE_SERVICE_ACCOUNT_PATH).
   When NOT configured the backend runs in DEGRADED mode: Firebase
   verification is unavailable, /auth/firebase returns 503, and only
   Telegram WebApp auth (below) works. The app must NOT silently accept
   unverified tokens — degraded mode fails closed.

2. Telegram WebApp initData (bot / WebApp). Verified with HMAC-SHA256
   exactly per Telegram's official scheme:
   secret = HMAC_SHA256(key=b"WebAppData", msg=bot_token)
   check  = HMAC_SHA256(key=secret, msg=data_check_string)
   where data_check_string is the initData pairs (except ``hash``),
   sorted by key and joined with ``\\n``. ``auth_date`` must be recent
   (default max age 24h). No service account is needed for this path.

3. Backend service token (server-to-server only: the Telegram bot's
   mirror writes). When ``BACKEND_SERVICE_TOKEN`` is configured, a
   Bearer token equal to it (constant-time compare) authenticates as
   a dedicated service principal with admin scope. When it is NOT
   configured this path is disabled and fails closed — an empty
   configured token never matches. The token must be long/random,
   rotated, and never shipped in the app (see SECURITY_AUDIT.md).

NEVER invent a service-account JSON. If none is configured, the backend
logs a clear warning at startup and refuses Firebase auth.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import time
from urllib.parse import parse_qsl

from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from .config import get_settings
from .database import get_db
from .models import User, UserIdentity, UserRole

logger = logging.getLogger("kism.auth")

bearer_scheme = HTTPBearer(auto_error=False)

_firebase_app = None
_firebase_error: str | None = None


def init_firebase():
    """Initialise firebase-admin lazily. Returns the app or None.

    Safe to call repeatedly; failure is recorded, not raised, so the
    backend can still start in degraded mode.
    """
    global _firebase_app, _firebase_error
    if _firebase_app is not None:
        return _firebase_app
    settings = get_settings()
    if not settings.firebase_configured:
        _firebase_error = (
            "Firebase not configured: set FIREBASE_PROJECT_ID and "
            "FIREBASE_SERVICE_ACCOUNT_JSON (or _PATH). Running degraded: "
            "Firebase ID-token auth is unavailable."
        )
        logger.warning(_firebase_error)
        return None
    try:
        import firebase_admin
        from firebase_admin import credentials

        if settings.firebase_service_account_json:
            cred = credentials.Certificate(json.loads(settings.firebase_service_account_json))
        else:
            cred = credentials.Certificate(settings.firebase_service_account_path)
        _firebase_app = firebase_admin.initialize_app(
            cred, {"projectId": settings.firebase_project_id}
        )
        logger.info("Firebase Admin initialised for project %s", settings.firebase_project_id)
        return _firebase_app
    except Exception as exc:  # noqa: BLE001 - must fail closed, not crash boot
        _firebase_error = f"Firebase initialisation failed: {exc}"
        logger.error(_firebase_error)
        return None


def firebase_configured() -> bool:
    return init_firebase() is not None


def verify_firebase_token(id_token: str) -> dict:
    """Verify a Firebase ID token. Raises HTTPException on any failure."""
    app = init_firebase()
    if app is None:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Firebase authentication is not configured on this backend",
        )
    try:
        from firebase_admin import auth as firebase_auth

        return firebase_auth.verify_id_token(id_token, app=app)
    except Exception as exc:  # noqa: BLE001 - map all verification failures to 401
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=f"Invalid or expired Firebase token: {exc}",
        ) from exc


# ---------------------------------------------------------------- Telegram WebApp
def verify_telegram_init_data(init_data: str, bot_token: str, max_age_seconds: int = 86400) -> dict:
    """Verify Telegram WebApp initData per Telegram's official HMAC scheme.

    Returns the parsed ``user`` dict. Raises ValueError on any failure.
    """
    pairs = dict(parse_qsl(init_data, keep_blank_values=True))
    received_hash = pairs.pop("hash", None)
    if not received_hash:
        raise ValueError("initData is missing the hash field")
    data_check_string = "\n".join(f"{k}={pairs[k]}" for k in sorted(pairs))
    secret = hmac.new(b"WebAppData", bot_token.encode(), hashlib.sha256).digest()
    expected = hmac.new(secret, data_check_string.encode(), hashlib.sha256).hexdigest()
    if not hmac.compare_digest(expected, received_hash):
        raise ValueError("initData hash mismatch")
    auth_date = int(pairs.get("auth_date", "0") or 0)
    if auth_date and time.time() - auth_date > max_age_seconds:
        raise ValueError("initData is expired")
    user_raw = pairs.get("user")
    if not user_raw:
        raise ValueError("initData has no user field")
    return json.loads(user_raw)


# ---------------------------------------------------------------- current user
class CurrentUser:
    """Authenticated principal: the DB user plus their roles.

    ``is_service`` marks the server-to-server service principal (the
    Telegram bot's mirror writes): it has admin scope but is not a
    human user — audit logs should record ``auth_method="service"``.
    """

    def __init__(self, user: User, roles: list[str], auth_method: str, is_service: bool = False):
        self.user = user
        self.roles = roles
        self.auth_method = auth_method
        self.is_service = is_service

    @property
    def id(self) -> int:
        return self.user.id

    def has_role(self, role: str) -> bool:
        return role in self.roles


def _get_or_create_service_user(db: Session) -> User:
    """The persistent DB row behind the service principal.

    Identified by the ``service`` identity ``backend-service`` so it is
    a normal user row (valid FK target for created_by/uploader columns)
    and shows up in audit logs as the service actor. Created lazily on
    first service-token auth; the unique identity constraint makes the
    get-or-create race-safe.
    """
    identity = (
        db.query(UserIdentity)
        .filter_by(provider="service", provider_user_id="backend-service")
        .first()
    )
    if identity:
        return identity.user
    user = User(real_name="Backend service", status="ok")
    db.add(user)
    db.flush()
    db.add(UserIdentity(user_id=user.id, provider="service", provider_user_id="backend-service"))
    db.add(UserRole(user_id=user.id, role="admin"))
    db.commit()
    return user


def _load_or_create_user(db: Session, *, firebase_uid: str | None, telegram_id: int | None) -> User:
    """Resolve a user by identity; create a pending user on first sight."""
    provider, provider_uid = (
        ("firebase", firebase_uid) if firebase_uid else ("telegram", str(telegram_id))
    )
    identity = (
        db.query(UserIdentity)
        .filter_by(provider=provider, provider_user_id=provider_uid)
        .first()
    )
    if identity:
        return identity.user
    user = User(status="pending")
    db.add(user)
    db.flush()
    db.add(UserIdentity(user_id=user.id, provider=provider, provider_user_id=provider_uid))
    db.add(UserRole(user_id=user.id, role="student"))
    db.commit()
    return user


def get_current_user(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_scheme),
    db: Session = Depends(get_db),
) -> CurrentUser:
    """Bearer token auth.

    The token is tried in order:
    1. the configured backend service token (server-to-server only);
    2. a Telegram session token issued by /auth/telegram (``tg_...``);
    3. a Firebase ID token.
    All paths fail closed. A wrong token is never accepted as a service
    token: the check runs only when a token is configured, and uses a
    constant-time compare so an unset token can never match (empty ==
    empty is explicitly excluded). When Firebase is unconfigured, a
    token that matches neither the service token nor a ``tg_`` session
    is rejected with 401 at once — it never reaches Firebase
    verification, which would otherwise answer 503.
    """
    if credentials is None:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Not authenticated")
    token = credentials.credentials
    # 1. Service token (bot mirror writes). Checked first so the bot
    #    never falls through to Firebase verification (which would 503
    #    in degraded mode and 401 otherwise).
    configured_service_token = get_settings().backend_service_token
    if configured_service_token and hmac.compare_digest(token, configured_service_token):
        service_user = _get_or_create_service_user(db)
        logger.info("Service-token auth accepted (server-to-server principal)")
        return CurrentUser(user=service_user, roles=["admin"], auth_method="service", is_service=True)
    # 2. Telegram session tokens are issued by us as "tg_<session_id>".
    if token.startswith("tg_"):
        from .models import Session as AuthSession

        session = (
            db.query(AuthSession)
            .filter_by(session_id=token[3:], status="approved")
            .first()
        )
        if session is None or session.user_id is None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid session token"
            )
        user = db.get(User, session.user_id)
    else:
        # Firebase ID token path. When Firebase is NOT configured this
        # token cannot be a Firebase token either — it is simply a
        # wrong token (e.g. a wrong service token). Return 401
        # immediately and NEVER fall through to Firebase verification:
        # verify_firebase_token() answers 503 when unconfigured, which
        # misreports a bad credential as a backend outage. (The
        # /auth/firebase login endpoint keeps its own 503: there the
        # caller explicitly asked for Firebase login, so "service
        # unavailable" is the honest answer.)
        if not firebase_configured():
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid bearer token",
            )
        decoded = verify_firebase_token(token)
        firebase_uid = decoded.get("uid")
        if not firebase_uid:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED, detail="Token has no uid"
            )
        user = _load_or_create_user(db, firebase_uid=firebase_uid, telegram_id=None)
    if user is None or user.is_banned or user.deleted_at is not None:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="User is not allowed")
    roles = [r.role for r in user.roles]
    return CurrentUser(user=user, roles=roles, auth_method="firebase" if not token.startswith("tg_") else "telegram")
