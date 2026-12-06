"""Files router — metadata only. File bytes live in the Telegram storage
channel (v3.1 file pipe); this API stores/validates metadata."""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser, get_current_user
from ..database import get_db
from ..models import FileRecord
from ..outbox import publish
from ..rbac import require_teacher_or_admin
from ..schemas import FileCreate, FileOut
from ..services import validate_file_metadata

router = APIRouter(prefix="/files", tags=["files"])


@router.get("", response_model=list[FileOut])
def list_files(
    subject: str | None = None,
    category: str | None = None,
    db: Session = Depends(get_db),
    current: CurrentUser = Depends(get_current_user),
):
    query = db.query(FileRecord).filter(FileRecord.deleted_at.is_(None))
    if subject:
        query = query.filter(FileRecord.subject == subject)
    if category:
        query = query.filter(FileRecord.category == category)
    return query.order_by(FileRecord.created_at.desc()).all()


@router.post("", response_model=FileOut, status_code=201)
def create_file(body: FileCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    validate_file_metadata(
        file_id=body.file_id, category=body.category,
        mime_type=body.mime_type, size_bytes=body.size_bytes,
    )
    if db.query(FileRecord).filter_by(file_id=body.file_id).first():
        raise HTTPException(status_code=409, detail="file_id already registered")
    record = FileRecord(
        uploader_id=current.id,
        subject=body.subject,
        title=body.title,
        file_id=body.file_id,
        storage_msg_id=body.storage_msg_id,
        file_name=body.file_name,
        category=body.category,
        mime_type=body.mime_type,
        size_bytes=body.size_bytes,
    )
    db.add(record)
    db.flush()
    publish(db, aggregate_type="file", aggregate_id=record.id, event_type="file.created",
            payload={"id": record.id, "title": record.title, "subject": record.subject,
                     "category": record.category, "file_id": record.file_id,
                     # The app registers the bot's file row id as
                     # file_id; mirror it as botFileId so the
                     # Firestore projection carries the id the app's
                     # download lookup (classFileBotFileId) reads.
                     "botFileId": record.file_id})
    db.commit()
    db.refresh(record)
    return record


@router.delete("/{file_id}", status_code=204)
def delete_file(file_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(require_teacher_or_admin)):
    from datetime import datetime, timezone

    record = db.query(FileRecord).filter(FileRecord.id == file_id, FileRecord.deleted_at.is_(None)).first()
    if record is None:
        raise HTTPException(status_code=404, detail="File not found")
    if not current.has_role("admin") and record.uploader_id != current.id:
        raise HTTPException(status_code=403, detail="You may only delete your own files")
    record.deleted_at = datetime.now(timezone.utc)
    publish(db, aggregate_type="file", aggregate_id=record.id, event_type="file.deleted",
            payload={"id": record.id})
    db.commit()
    return None
