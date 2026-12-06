"""Streams router — the Flutter app's stream/subject concept mapped
onto the existing Class / Subject models.

A "stream" IS a Class (``Class.name`` is the stream name, e.g.
'علوم تجريبية'); a stream's subjects are Subject rows whose
``stream`` is that class's stream (falling back to the class name).
The app reads streams/subjects from the Firestore projection; these
writes go through Postgres + the outbox like every other write.
"""

from __future__ import annotations

from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser
from ..database import get_db
from ..models import Class, Subject
from ..outbox import publish
from ..rbac import require_admin
from ..schemas import ClassCreate, ClassOut, StreamSubjectCreate, SubjectOut

router = APIRouter(prefix="/streams", tags=["streams"])


def _get_stream_or_404(db: Session, stream_id: int) -> Class:
    klass = db.query(Class).filter(Class.id == stream_id, Class.deleted_at.is_(None)).first()
    if klass is None:
        raise HTTPException(status_code=404, detail="Stream not found")
    return klass


@router.post("", response_model=ClassOut, status_code=201)
def create_stream(body: ClassCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    if db.query(Class).filter_by(name=body.name, year=body.year).first():
        raise HTTPException(status_code=409, detail="Stream already exists")
    klass = Class(name=body.name, stream=body.stream, year=body.year)
    db.add(klass)
    db.flush()
    publish(db, aggregate_type="class", aggregate_id=klass.id, event_type="class.created",
            payload={"id": klass.id, "name": klass.name})
    db.commit()
    db.refresh(klass)
    return klass


@router.delete("/{stream_id}", status_code=204)
def delete_stream(stream_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    klass = _get_stream_or_404(db, stream_id)
    klass.deleted_at = datetime.now(timezone.utc)
    publish(db, aggregate_type="class", aggregate_id=klass.id, event_type="class.deleted",
            payload={"id": klass.id, "name": klass.name})
    db.commit()
    return None


@router.post("/{stream_id}/subjects", response_model=SubjectOut)
def add_subject(stream_id: int, body: StreamSubjectCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    from fastapi.responses import JSONResponse

    klass = _get_stream_or_404(db, stream_id)
    existing = db.query(Subject).filter_by(name=body.subject).first()
    if existing is not None:
        # Subject names are globally unique: the subject already
        # exists (possibly under another stream). Return it with 200 —
        # the app treats add as idempotent.
        return existing
    subject = Subject(name=body.subject, stream=klass.stream or klass.name)
    db.add(subject)
    db.flush()
    publish(db, aggregate_type="subject", aggregate_id=subject.id, event_type="subject.created",
            payload={"id": subject.id, "name": subject.name, "stream": subject.stream})
    db.commit()
    db.refresh(subject)
    return JSONResponse(
        status_code=201,
        content=SubjectOut.model_validate(subject).model_dump(mode="json"),
    )


@router.delete("/{stream_id}/subjects", status_code=204)
def remove_subject(stream_id: int, subject: str, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    _get_stream_or_404(db, stream_id)
    row = db.query(Subject).filter_by(name=subject).first()
    if row is None:
        raise HTTPException(status_code=404, detail="Subject not found")
    db.delete(row)
    publish(db, aggregate_type="subject", aggregate_id=row.id, event_type="subject.deleted",
            payload={"id": row.id, "name": row.name})
    db.commit()
    return None
