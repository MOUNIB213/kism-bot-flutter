"""Students and teachers routers."""

from __future__ import annotations

from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from ..auth import CurrentUser
from ..database import get_db
from ..models import Student, Teacher, User, UserIdentity, UserRole
from ..outbox import publish
from ..rbac import require_admin, require_teacher_or_admin
from ..schemas import StudentCreate, StudentOut, TeacherCreate, TeacherOut, TeacherSync

students_router = APIRouter(prefix="/students", tags=["students"])
teachers_router = APIRouter(prefix="/teachers", tags=["teachers"])


@students_router.get("", response_model=list[StudentOut])
def list_students(db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    return db.query(Student).filter(Student.deleted_at.is_(None)).all()


@students_router.post("", response_model=StudentOut, status_code=201)
def create_student(body: StudentCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    student = Student(user_id=body.user_id, stream=body.stream, class_id=body.class_id)
    db.add(student)
    try:
        db.flush()
    except IntegrityError:
        # One Student profile per user: a second create is a conflict,
        # not a 500 — the bot client retries via re-list on this.
        db.rollback()
        raise HTTPException(status_code=409, detail="Student profile already exists for this user")
    publish(db, aggregate_type="student", aggregate_id=student.id, event_type="student.created",
            payload={"id": student.id, "user_id": student.user_id, "stream": student.stream})
    db.commit()
    db.refresh(student)
    return student


@students_router.get("/{student_id}", response_model=StudentOut)
def get_student(student_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    from fastapi import HTTPException

    student = db.query(Student).filter(Student.id == student_id, Student.deleted_at.is_(None)).first()
    if student is None:
        raise HTTPException(status_code=404, detail="Student not found")
    return student


@teachers_router.get("", response_model=list[TeacherOut])
def list_teachers(db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    return db.query(Teacher).filter(Teacher.deleted_at.is_(None)).all()


@teachers_router.post("", response_model=TeacherOut, status_code=201)
def create_teacher(body: TeacherCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    teacher = Teacher(user_id=body.user_id, subject=body.subject, bio=body.bio)
    db.add(teacher)
    db.flush()
    publish(db, aggregate_type="teacher", aggregate_id=teacher.id, event_type="teacher.created",
            payload={"id": teacher.id, "user_id": teacher.user_id, "subject": teacher.subject})
    db.commit()
    db.refresh(teacher)
    return teacher


@teachers_router.get("/{teacher_id}", response_model=TeacherOut)
def get_teacher(teacher_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    from fastapi import HTTPException

    teacher = db.query(Teacher).filter(Teacher.id == teacher_id, Teacher.deleted_at.is_(None)).first()
    if teacher is None:
        raise HTTPException(status_code=404, detail="Teacher not found")
    return teacher


@teachers_router.delete("/{teacher_id}", status_code=204)
def delete_teacher(teacher_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    teacher = db.query(Teacher).filter(Teacher.id == teacher_id, Teacher.deleted_at.is_(None)).first()
    if teacher is None:
        raise HTTPException(status_code=404, detail="Teacher not found")
    teacher.deleted_at = datetime.now(timezone.utc)
    publish(db, aggregate_type="teacher", aggregate_id=teacher.id, event_type="teacher.deleted",
            payload={"id": teacher.id, "user_id": teacher.user_id})
    db.commit()
    return None


@teachers_router.post("/sync", response_model=TeacherOut)
def sync_teacher(body: TeacherSync, db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    """Upsert a teacher by name + subject (+ stream) — the app sends a
    teacher by name, not by user id (see syncSelfTeacher).

    Match order: (1) Telegram identity, when ``telegramId`` is given;
    (2) an existing teacher whose user has the same real name and
    subject (and stream, when given); (3) create a new user + teacher
    profile. A Telegram id already linked to a different user is a
    409 — identities are never silently re-pointed.
    """
    teacher: Teacher | None = None
    user: User | None = None
    if body.telegram_id is not None:
        identity = (
            db.query(UserIdentity)
            .filter_by(provider="telegram", provider_user_id=str(body.telegram_id))
            .first()
        )
        if identity is not None:
            user = identity.user
            teacher = user.teacher_profile
    if teacher is None:
        query = (
            db.query(Teacher)
            .join(User, Teacher.user_id == User.id)
            .filter(User.real_name == body.name, Teacher.subject == body.subject)
        )
        if body.stream:
            query = query.filter(User.stream == body.stream)
        teacher = query.first()
        if teacher is not None:
            user = teacher.user
    if teacher is not None and user is not None:
        if body.stream:
            user.stream = body.stream
        teacher.subject = body.subject
        teacher.deleted_at = None  # a sync revives a soft-deleted entry
        if body.telegram_id is not None and not any(
            i.provider == "telegram" and i.provider_user_id == str(body.telegram_id)
            for i in user.identities
        ):
            db.add(UserIdentity(user_id=user.id, provider="telegram", provider_user_id=str(body.telegram_id)))
        publish(db, aggregate_type="teacher", aggregate_id=teacher.id, event_type="teacher.updated",
                payload={"id": teacher.id, "user_id": teacher.user_id, "subject": teacher.subject})
        db.commit()
        db.refresh(teacher)
        return teacher
    # No match: create the user + teacher profile.
    user = User(real_name=body.name, stream=body.stream, status="ok")
    db.add(user)
    db.flush()
    db.add(UserRole(user_id=user.id, role="teacher"))
    if body.telegram_id is not None:
        db.add(UserIdentity(user_id=user.id, provider="telegram", provider_user_id=str(body.telegram_id)))
    teacher = Teacher(user_id=user.id, subject=body.subject)
    db.add(teacher)
    db.flush()
    publish(db, aggregate_type="user", aggregate_id=user.id, event_type="user.created",
            payload={"id": user.id, "real_name": user.real_name, "role": "teacher"})
    publish(db, aggregate_type="teacher", aggregate_id=teacher.id, event_type="teacher.created",
            payload={"id": teacher.id, "user_id": teacher.user_id, "subject": teacher.subject})
    db.commit()
    db.refresh(teacher)
    return teacher
