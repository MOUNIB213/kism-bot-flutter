"""Lessons and announcements routers."""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser, get_current_user
from ..database import get_db
from ..models import Announcement, Class, Lesson
from ..outbox import publish
from ..rbac import require_teacher_or_admin
from ..repositories import get_teacher_for_user, resolve_teacher_by_telegram
from ..schemas import AnnouncementCreate, AnnouncementOut, LessonCreate, LessonOut

lessons_router = APIRouter(prefix="/lessons", tags=["lessons"])
announcements_router = APIRouter(prefix="/announcements", tags=["announcements"])


@lessons_router.get("", response_model=list[LessonOut])
def list_lessons(db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    return db.query(Lesson).filter(Lesson.deleted_at.is_(None)).order_by(Lesson.created_at.desc()).all()


@lessons_router.post("", response_model=LessonOut, status_code=201)
def create_lesson(body: LessonCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    teacher = get_teacher_for_user(db, current.id)
    lesson = Lesson(
        teacher_id=teacher.id if teacher else None,
        subject_id=body.subject_id,
        title=body.title,
        body=body.body,
        stream=body.stream,
    )
    db.add(lesson)
    db.flush()
    publish(db, aggregate_type="lesson", aggregate_id=lesson.id, event_type="lesson.created",
            payload={"id": lesson.id, "title": lesson.title, "stream": lesson.stream})
    db.commit()
    db.refresh(lesson)
    return lesson


@announcements_router.get("", response_model=list[AnnouncementOut])
def list_announcements(db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    return db.query(Announcement).filter(Announcement.deleted_at.is_(None)).order_by(Announcement.created_at.desc()).all()


@announcements_router.post("", response_model=AnnouncementOut, status_code=201)
def create_announcement(body: AnnouncementCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    teacher = get_teacher_for_user(db, current.id)
    if body.teacher_telegram_id is not None and current.is_service:
        # Bot mirror assertion — see grades.create_grade.
        asserted = resolve_teacher_by_telegram(db, body.teacher_telegram_id)
        if asserted is not None:
            teacher = asserted
    target_type = body.target_type
    target_ids = list(body.target_ids)
    if body.target is not None:
        # Flutter client shape: `target` is 'all' or a stream NAME;
        # `stream` carries the name when the target is a stream. The
        # client never knows class int ids, so resolve the name here.
        target = body.target.strip()
        if target in ("", "all"):
            target_type, target_ids = "all", []
        else:
            stream_name = (body.stream or target).strip()
            klass = db.query(Class).filter(Class.name == stream_name).first()
            if klass is None:
                raise HTTPException(status_code=404, detail=f"Stream not found: {stream_name}")
            target_type, target_ids = "stream", [klass.id]
    ann = Announcement(
        teacher_id=teacher.id if teacher else None,
        title=body.title,
        body=body.body,
        target_type=target_type,
        target_ids=target_ids,
    )
    db.add(ann)
    db.flush()
    publish(db, aggregate_type="announcement", aggregate_id=ann.id, event_type="announcement.created",
            payload={"id": ann.id, "title": ann.title, "target_type": ann.target_type,
                     "target_ids": ann.target_ids})
    db.commit()
    db.refresh(ann)
    return ann


@announcements_router.delete("/{announcement_id}", status_code=204)
def delete_announcement(announcement_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    from datetime import datetime, timezone

    ann = db.query(Announcement).filter(Announcement.id == announcement_id, Announcement.deleted_at.is_(None)).first()
    if ann is None:
        raise HTTPException(status_code=404, detail="Announcement not found")
    ann.deleted_at = datetime.now(timezone.utc)
    publish(db, aggregate_type="announcement", aggregate_id=ann.id, event_type="announcement.deleted",
            payload={"id": ann.id})
    db.commit()
    return None
