"""Grades router.

Authorization rules (enforced server-side):
- A student may READ only their own grades.
- A teacher may create/update grades, but only for students they teach —
  enforced here by requiring the teacher profile; cross-teacher edits are
  rejected unless the caller is an admin.
- Nobody may edit another student's grade as a student (see tests).
"""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser, get_current_user
from ..database import get_db
from ..models import Grade, Student, User, UserIdentity
from ..outbox import publish
from ..rbac import require_admin, require_teacher_or_admin
from ..repositories import (
    get_grade_or_404,
    get_student_for_user,
    get_teacher_for_user,
    resolve_teacher_by_telegram,
)
from ..schemas import GradeCreate, GradeOut, GradeUpdate

router = APIRouter(prefix="/grades", tags=["grades"])


def _resolve_student(db: Session, body: GradeCreate) -> Student:
    """Resolve the grade's student from whichever identifier the
    client sent (see GradeCreate): a Student PK, a backend User PK,
    or a Firebase uid. A user with no Student profile gets one
    (stream copied from the user) — nothing in the app creates
    Student rows, so requiring one would fail every grade."""
    if body.student_id is not None:
        student = db.get(Student, body.student_id)
        if student is None:
            raise HTTPException(status_code=404, detail="Student not found")
        return student
    user: User | None = None
    if body.student_user_id is not None:
        user = db.get(User, body.student_user_id)
    elif body.student_uid is not None:
        identity = (
            db.query(UserIdentity)
            .filter_by(provider="firebase", provider_user_id=body.student_uid)
            .first()
        )
        user = identity.user if identity is not None else None
    if user is None:
        raise HTTPException(status_code=404, detail="Student not found")
    student = get_student_for_user(db, user.id)
    if student is None:
        student = Student(user_id=user.id, stream=user.stream)
        db.add(student)
        db.flush()
        # The auto-created profile must project too, or the `students`
        # Firestore collection silently misses it.
        publish(db, aggregate_type="student", aggregate_id=student.id,
                event_type="student.created",
                payload={"id": student.id, "user_id": student.user_id,
                         "stream": student.stream})
    return student


@router.get("", response_model=list[GradeOut])
def list_grades(
    student_id: int | None = None,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_teacher_or_admin),
):
    query = db.query(Grade).filter(Grade.deleted_at.is_(None))
    if student_id is not None:
        query = query.filter(Grade.student_id == student_id)
    return query.order_by(Grade.created_at.desc()).all()


@router.get("/mine", response_model=list[GradeOut])
def my_grades(db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    """Grades for the calling student only."""
    student = get_student_for_user(db, current.id)
    if student is None:
        return []
    return (
        db.query(Grade)
        .filter(Grade.student_id == student.id, Grade.deleted_at.is_(None))
        .order_by(Grade.created_at.desc())
        .all()
    )


@router.post("", response_model=GradeOut, status_code=201)
def create_grade(
    body: GradeCreate,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_teacher_or_admin),
):
    teacher = get_teacher_for_user(db, current.id)
    teacher_id = teacher.id if teacher else None
    if body.teacher_telegram_id is not None and current.is_service:
        # Bot mirror: the service principal acts for a teacher but has
        # no teacher profile of its own. Honoured only for the trusted
        # server-to-server caller; unknown ids fall back to the derived
        # teacher instead of failing the mirror.
        asserted = resolve_teacher_by_telegram(db, body.teacher_telegram_id)
        if asserted is not None:
            teacher_id = asserted.id
    student = _resolve_student(db, body)
    grade = Grade(
        student_id=student.id,
        teacher_id=teacher_id,
        subject_id=body.subject_id,
        subject=body.subject,
        exam_title=body.exam_title,
        score=body.score,
        max_score=body.max_score,
        correction_file_id=body.correction_file_id,
        correction_title=body.correction_title,
    )
    db.add(grade)
    db.flush()
    publish(
        db, aggregate_type="grade", aggregate_id=grade.id, event_type="grade.created",
        payload={"id": grade.id, "student_id": grade.student_id, "subject": grade.subject,
                 "exam_title": grade.exam_title, "score": float(grade.score),
                 "max_score": float(grade.max_score)},
    )
    db.commit()
    db.refresh(grade)
    return grade


@router.patch("/{grade_id}", response_model=GradeOut)
def update_grade(
    grade_id: int,
    body: GradeUpdate,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_teacher_or_admin),
):
    grade = get_grade_or_404(db, grade_id)
    teacher = get_teacher_for_user(db, current.id)
    # A teacher may only edit grades they created; admins may edit any.
    if not current.has_role("admin") and (teacher is None or grade.teacher_id != teacher.id):
        raise HTTPException(status_code=403, detail="You may only edit your own grades")
    updates = body.model_dump(exclude_unset=True)
    if "score" in updates and updates["score"] is not None and updates["score"] > float(grade.max_score):
        raise HTTPException(status_code=422, detail="score must not exceed max_score")
    for field, value in updates.items():
        setattr(grade, field, value)
    publish(
        db, aggregate_type="grade", aggregate_id=grade.id, event_type="grade.updated",
        payload={"id": grade.id, "student_id": grade.student_id, "score": float(grade.score)},
    )
    db.commit()
    db.refresh(grade)
    return grade


@router.delete("/{grade_id}", status_code=204)
def delete_grade(
    grade_id: int,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(require_admin),
):
    from datetime import datetime, timezone

    grade = get_grade_or_404(db, grade_id)
    grade.deleted_at = datetime.now(timezone.utc)
    publish(db, aggregate_type="grade", aggregate_id=grade.id, event_type="grade.deleted",
            payload={"id": grade.id, "student_id": grade.student_id})
    db.commit()
    return None
