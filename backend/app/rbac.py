"""Role-based access control.

Roles: admin | teacher | student. Checks are server-side dependencies —
never trust a role claimed by the client. A student can never promote
themselves: role assignment lives behind ``require_admin`` only.
"""

from __future__ import annotations

from fastapi import Depends, HTTPException, status

from .auth import CurrentUser, get_current_user

ROLE_ADMIN = "admin"
ROLE_TEACHER = "teacher"
ROLE_STUDENT = "student"


def require_roles(*roles: str):
    def _dep(current: CurrentUser = Depends(get_current_user)) -> CurrentUser:
        if not any(current.has_role(r) for r in roles):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Requires one of these roles: {', '.join(roles)}",
            )
        return current

    return _dep


def require_admin(current: CurrentUser = Depends(get_current_user)) -> CurrentUser:
    if not current.has_role(ROLE_ADMIN):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Admin role required")
    return current


def require_service(current: CurrentUser = Depends(get_current_user)) -> CurrentUser:
    """Service-token only: the caller must be the server-to-server
    service principal (auth_method == "service"). A human admin token
    is NOT enough — the bot's mirror-write endpoints (user upsert by
    Telegram id, channel upsert) accept no other credential. A wrong
    credential is an authentication failure (401), not a 403.
    """
    if not current.is_service:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Service token required",
        )
    return current


def require_teacher_or_admin(current: CurrentUser = Depends(get_current_user)) -> CurrentUser:
    if not (current.has_role(ROLE_TEACHER) or current.has_role(ROLE_ADMIN)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN, detail="Teacher or admin role required"
        )
    return current
