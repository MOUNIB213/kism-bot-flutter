"""Thin repositories: query helpers shared by routers/services.

Kept intentionally thin — no dead abstraction layers. Routers use these
for the common lookups; anything more specific lives in the router.
"""

from __future__ import annotations

from sqlalchemy.orm import Session

from ..models import Grade, Student, Teacher, User


def get_user_or_404(db: Session, user_id: int) -> User:
    user = db.query(User).filter(User.id == user_id, User.deleted_at.is_(None)).first()
    if user is None:
        from fastapi import HTTPException

        raise HTTPException(status_code=404, detail="User not found")
    return user


def get_student_for_user(db: Session, user_id: int) -> Student | None:
    return db.query(Student).filter_by(user_id=user_id).first()


def get_teacher_for_user(db: Session, user_id: int) -> Teacher | None:
    return db.query(Teacher).filter_by(user_id=user_id).first()


def resolve_teacher_by_telegram(db: Session, telegram_id: int) -> Teacher | None:
    """Teacher row for a Telegram id, or None.

    Used only for service-principal assertions (the bot mirrors a grade
    or announcement on behalf of a teacher): the caller is the trusted
    server-to-server bot, not a human user, so it may name the teacher
    it acts for. Unknown ids return None — the caller falls back to
    the derived teacher instead of failing the mirror.
    """
    from ..models import UserIdentity

    identity = (
        db.query(UserIdentity)
        .filter_by(provider="telegram", provider_user_id=str(telegram_id))
        .first()
    )
    if identity is None:
        return None
    return get_teacher_for_user(db, identity.user_id)


def get_grade_or_404(db: Session, grade_id: int) -> Grade:
    grade = db.query(Grade).filter(Grade.id == grade_id, Grade.deleted_at.is_(None)).first()
    if grade is None:
        from fastapi import HTTPException

        raise HTTPException(status_code=404, detail="Grade not found")
    return grade
