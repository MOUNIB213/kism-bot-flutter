"""Classes and subjects routers (admin-managed reference data)."""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser
from ..database import get_db
from ..models import Class, Subject
from ..outbox import publish
from ..rbac import require_admin, require_teacher_or_admin
from ..schemas import ClassCreate, ClassOut, SubjectCreate, SubjectOut

classes_router = APIRouter(prefix="/classes", tags=["classes"])
subjects_router = APIRouter(prefix="/subjects", tags=["subjects"])


@classes_router.get("", response_model=list[ClassOut])
def list_classes(db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    return db.query(Class).filter(Class.deleted_at.is_(None)).all()


@classes_router.post("", response_model=ClassOut, status_code=201)
def create_class(body: ClassCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    if db.query(Class).filter_by(name=body.name, year=body.year).first():
        raise HTTPException(status_code=409, detail="Class already exists")
    klass = Class(name=body.name, stream=body.stream, year=body.year)
    db.add(klass)
    db.flush()
    publish(db, aggregate_type="class", aggregate_id=klass.id, event_type="class.created",
            payload={"id": klass.id, "name": klass.name})
    db.commit()
    db.refresh(klass)
    return klass


@subjects_router.get("", response_model=list[SubjectOut])
def list_subjects(db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    return db.query(Subject).all()


@subjects_router.post("", response_model=SubjectOut, status_code=201)
def create_subject(body: SubjectCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    if db.query(Subject).filter_by(name=body.name).first():
        raise HTTPException(status_code=409, detail="Subject already exists")
    subject = Subject(name=body.name, stream=body.stream)
    db.add(subject)
    db.flush()
    publish(db, aggregate_type="subject", aggregate_id=subject.id, event_type="subject.created",
            payload={"id": subject.id, "name": subject.name})
    db.commit()
    db.refresh(subject)
    return subject
