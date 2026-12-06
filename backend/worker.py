"""Outbox worker: polls outbox_events and projects them into Firestore.

Firestore writes happen ONLY here — never from clients, never from the
API process. When firebase-admin is not configured the worker logs a
warning and leaves events pending (it never marks them succeeded and
never deletes them).

Retries use exponential backoff (2^attempt seconds, capped at 5 min).
After ``outbox_max_attempts`` failures an event is marked ``dead``
(dead-letter) and needs manual review — it is never silently dropped.

Run:  python -m worker   (from the backend/ directory)
"""

from __future__ import annotations

import logging
import time
from datetime import datetime, timezone

from sqlalchemy import func
from sqlalchemy.orm import Session

from app.auth import init_firebase
from app.config import get_settings
from app.database import SessionLocal
from app.models import (
    Grade,
    Message,
    Notification,
    OutboxEvent,
    Student,
    SyncStatus,
    Teacher,
    User,
    UserIdentity,
)

logger = logging.getLogger("kism.worker")

# aggregate_type -> Firestore collection name.
# NOTE (streams): the Flutter app reads the ``streams`` collection
# (docs ``{name, subjects: [string]}``, SYSTEM_ARCHITECTURE.md §4.2) —
# there is NO ``classes`` collection in the read-model, so Class rows
# project to ``streams``. A "stream" IS a Class (routers/streams.py).
COLLECTIONS = {
    "user": "users",
    "student": "students",
    "teacher": "teachers",
    "class": "streams",
    "subject": "subjects",
    "grade": "grades",
    "lesson": "lessons",
    "announcement": "announcements",
    "file": "classFiles",
    "message": "messages",
    # "notification" stays in COLLECTIONS as a registry marker, but the
    # documents live in the ``fileNotifications`` collection the admin
    # screen reads (v3.1 shape) — see _project_notification.
    "notification": "notifications",
    # Contract fix: config values project to the `config` collection
    # (document id is the config key, e.g. `config/channels`), and
    # conversations project to the `chats` collection the app reads.
    "config": "config",
    "conversation": "chats",
}

TARGET = "firestore"


def backoff_seconds(attempt: int) -> float:
    return min(2 ** attempt, 300.0)


def _firebase_uid_for(db: Session | None, user_id: int | None) -> str | None:
    """The Firebase uid of a user, for the read-model's ``*Uid`` fields.

    The app keys chats/messages by Firebase uid, not by integer user id.
    Returns None when the user has no linked Firebase identity.
    """
    if db is None or user_id is None:
        return None
    identity = (
        db.query(UserIdentity)
        .filter_by(provider="firebase", user_id=user_id)
        .first()
    )
    return identity.provider_user_id if identity else None


def _project_message(db_client, event: OutboxEvent, payload: dict, doc_id: str, db: Session | None) -> None:
    """Project a chat message under its chat document.

    The app reads ``chats/{chatId}/messages`` (firestore_data_service
    .watchMessages / SYSTEM_ARCHITECTURE.md §4.2) — a top-level
    ``messages`` collection is never read, so message events must land
    in the subcollection. The payload only carries ids, so the document
    is enriched from Postgres (``db`` is the batch session): the text,
    the sender's Firebase uid (``senderUid``) and a real ``createdAt``
    timestamp (a ``datetime`` writes as a Firestore Timestamp; the app's
    timestamp compare only understands Timestamp/DateTime).
    """
    conversation_id = payload.get("conversation_id")
    if conversation_id is None:
        raise ValueError(f"message event {event.id} has no conversation_id in payload")
    doc_ref = (
        db_client.collection("chats")
        .document(str(conversation_id))
        .collection("messages")
        .document(doc_id)
    )
    if event.event_type.endswith(".deleted"):
        doc_ref.delete()
        return
    data = dict(payload)
    if db is not None:
        msg = db.get(Message, event.aggregate_id)
        if msg is not None:
            data["text"] = msg.body
            if msg.created_at is not None:
                created_at = msg.created_at
                if created_at.tzinfo is None:
                    created_at = created_at.replace(tzinfo=timezone.utc)
                data["createdAt"] = created_at
            sender_uid = _firebase_uid_for(db, msg.sender_id) or str(msg.sender_id)
            data["senderUid"] = sender_uid
            data.setdefault("readBy", [sender_uid])
    if "body" in data and "text" not in data:
        data["text"] = data["body"]
    if "sender_id" in data and "senderUid" not in data:
        data["senderUid"] = str(data["sender_id"])
    data["_event_type"] = event.event_type
    data["_event_version"] = event.event_version
    doc_ref.set(data, merge=True)


def _project_subject(db_client, event: OutboxEvent, payload: dict, doc_id: str) -> None:
    """Project a subject event.

    The app does NOT read a ``subjects`` collection: it reads the
    ``subjects`` array embedded in the stream document
    (``streams/{id}.subjects``, subjectsForStream). A subject event
    that names its stream therefore updates that array on the matching
    stream document(s); only a subject with no stream (created via
    /subjects) falls back to the ``subjects`` collection.
    """
    stream_name = payload.get("stream")
    subject_name = payload.get("name")
    if stream_name and subject_name:
        matches = (
            db_client.collection("streams")
            .where("name", "==", stream_name)
            .stream()
        )
        found = False
        for snap in matches:
            found = True
            subjects = list((snap.to_dict() or {}).get("subjects") or [])
            if event.event_type.endswith(".deleted"):
                subjects = [s for s in subjects if s != subject_name]
            elif subject_name not in subjects:
                subjects.append(subject_name)
            snap.reference.set({"subjects": subjects}, merge=True)
        if found:
            return
        # No stream document (yet): fall through to the subjects
        # collection so the event is still projected somewhere.
    if event.event_type.endswith(".deleted"):
        db_client.collection("subjects").document(doc_id).delete()
    else:
        payload["_event_type"] = event.event_type
        payload["_event_version"] = event.event_version
        db_client.collection("subjects").document(doc_id).set(payload, merge=True)


def _project_grade(db_client, event: OutboxEvent, payload: dict, doc_id: str, db: Session | None) -> None:
    """Project a grade in the camelCase shape the app reads.

    The app queries ``grades`` by ``studentUid`` / ``teacherUid``
    (firestore_content_service.watchGradesForCurrentUser) and displays
    ``studentName`` / ``teacherName`` / ``examTitle`` / ``score`` — the
    raw outbox payload carries only Postgres ids and snake_case keys,
    so the document is enriched from Postgres (same pattern as
    _project_message). Without a session the payload is mapped to
    camelCase keys as-is.
    """
    data: dict = {
        "id": payload.get("id", event.aggregate_id),
        "subject": payload.get("subject"),
        "examTitle": payload.get("exam_title"),
        "score": payload.get("score"),
        "maxScore": payload.get("max_score"),
    }
    if "stream" in payload:
        data["stream"] = payload["stream"]
    if db is not None:
        grade = db.get(Grade, event.aggregate_id)
        if grade is not None:
            if grade.created_at is not None:
                created_at = grade.created_at
                if created_at.tzinfo is None:
                    created_at = created_at.replace(tzinfo=timezone.utc)
                data["createdAt"] = created_at
            data["score"] = float(grade.score)
            data["maxScore"] = float(grade.max_score)
            data["subject"] = grade.subject
            data["examTitle"] = grade.exam_title
            if grade.correction_file_id:
                data["correctionFileId"] = grade.correction_file_id
            if grade.correction_title:
                data["correctionTitle"] = grade.correction_title
            student = db.get(Student, grade.student_id)
            if student is not None:
                data["studentUid"] = _firebase_uid_for(db, student.user_id) or str(student.user_id)
                data["stream"] = student.stream
                suser = db.get(User, student.user_id)
                if suser is not None:
                    data["studentName"] = suser.real_name
            if grade.teacher_id is not None:
                teacher = db.get(Teacher, grade.teacher_id)
                if teacher is not None:
                    data["teacherUid"] = _firebase_uid_for(db, teacher.user_id) or str(teacher.user_id)
                    tuser = db.get(User, teacher.user_id)
                    if tuser is not None:
                        data["teacherName"] = tuser.real_name
    data = {k: v for k, v in data.items() if v is not None}
    data["_event_type"] = event.event_type
    data["_event_version"] = event.event_version
    db_client.collection("grades").document(doc_id).set(data, merge=True)


def _project_conversation(db_client, event: OutboxEvent, payload: dict, doc_id: str, db: Session | None) -> None:
    """Project a conversation to the ``chats`` doc the app reads.

    The app queries ``chats`` by ``participantUids`` (Firebase uids),
    but the outbox payload carries Postgres ``participant_ids`` — resolve
    each to its Firebase uid (falling back to the numeric id as a string
    when the user never linked Firebase).
    """
    if event.event_type.endswith(".deleted"):
        db_client.collection("chats").document(doc_id).delete()
        return
    uids = [
        _firebase_uid_for(db, uid) or str(uid)
        for uid in (payload.get("participant_ids") or [])
    ]
    data: dict = {
        "id": payload.get("id", event.aggregate_id),
        "title": payload.get("title"),
        "is_group": payload.get("is_group", False),
        "participantUids": uids,
    }
    if payload.get("created_by_id") is not None:
        data["createdByUid"] = _firebase_uid_for(db, payload["created_by_id"]) or str(payload["created_by_id"])
    data = {k: v for k, v in data.items() if v is not None}
    data["_event_type"] = event.event_type
    data["_event_version"] = event.event_version
    db_client.collection("chats").document(doc_id).set(data, merge=True)


def _project_notification(db_client, event: OutboxEvent, payload: dict, doc_id: str, db: Session | None) -> None:
    """Project a notification to the ``fileNotifications`` doc the admin
    screen reads (v3.1 shape: {fileId, fileTitle, type, message, read,
    createdAt, fromUid, fromName}).

    The backend stores notifications in Postgres and the app never reads
    the ``notifications`` collection — the worker is the bridge, so the
    outbox payload (title/body/kind + the JSON ``payload`` the client
    sent, e.g. {fileId, fromUid}) is translated into the
    file-notification shape here. ``notification.updated`` events (mark
    read) only merge ``read: True``.
    """
    if event.event_type.endswith(".updated") or payload.get("read") is True:
        db_client.collection("fileNotifications").document(doc_id).set({"read": True}, merge=True)
        return
    inner = payload.get("payload") or {}
    data: dict = {
        "id": payload.get("id", event.aggregate_id),
        "fileId": inner.get("fileId"),
        "fileTitle": payload.get("title"),
        "type": payload.get("kind"),
        "message": payload.get("body"),
        "read": False,
        "fromUid": inner.get("fromUid"),
    }
    if db is not None:
        notif = db.get(Notification, event.aggregate_id)
        if notif is not None and notif.created_at is not None:
            created_at = notif.created_at
            if created_at.tzinfo is None:
                created_at = created_at.replace(tzinfo=timezone.utc)
            data["createdAt"] = created_at
        sender_uid = inner.get("fromUid")
        if sender_uid:
            identity = (
                db.query(UserIdentity)
                .filter_by(provider="firebase", provider_user_id=str(sender_uid))
                .first()
            )
            if identity is not None:
                sender = db.get(User, identity.user_id)
                if sender is not None:
                    data["fromName"] = sender.real_name
    data = {k: v for k, v in data.items() if v is not None}
    data["_event_type"] = event.event_type
    data["_event_version"] = event.event_version
    db_client.collection("fileNotifications").document(doc_id).set(data, merge=True)


def project_event(db_client, event: OutboxEvent, db: Session | None = None) -> None:
    """Write one event's payload into Firestore. Raises on failure.

    The document id is the aggregate id — except when the payload
    carries ``_doc_id`` (config events: the document id must be the
    config key, e.g. ``channels``, because the app reads
    ``config/channels``). ``_doc_id`` is routing metadata, not data:
    it is stripped before the payload is written.

    ``db`` (the batch's SQLAlchemy session) is used only to enrich
    projections that need more than the event payload — chat messages
    (text / sender Firebase uid / createdAt), grades (studentUid /
    teacherUid / names), conversations (participantUids) and
    notifications (sender name / createdAt). Callers without a session
    (tests, one-off replays) still project the payload as-is, at the
    right path.
    """
    collection = COLLECTIONS.get(event.aggregate_type)
    if collection is None:
        raise ValueError(f"No Firestore collection mapped for {event.aggregate_type!r}")
    payload = dict(event.payload)
    doc_id = str(payload.pop("_doc_id", event.aggregate_id))
    if event.aggregate_type == "message":
        # "message" stays in COLLECTIONS as a registry marker, but the
        # documents live in the chats/{id}/messages subcollection.
        _project_message(db_client, event, payload, doc_id, db)
        return
    if event.aggregate_type == "subject":
        _project_subject(db_client, event, payload, doc_id)
        return
    if event.aggregate_type == "grade":
        if event.event_type.endswith(".deleted"):
            db_client.collection("grades").document(doc_id).delete()
        else:
            _project_grade(db_client, event, payload, doc_id, db)
        return
    if event.aggregate_type == "conversation":
        if event.event_type.endswith((".created", ".deleted")):
            _project_conversation(db_client, event, payload, doc_id, db)
            return
        # .read events fall through to the generic merge below.
    if event.aggregate_type == "notification":
        # "notification" stays in COLLECTIONS as a registry marker, but
        # the documents live in fileNotifications (see _project_notification).
        _project_notification(db_client, event, payload, doc_id, db)
        return
    if event.event_type.endswith(".deleted"):
        db_client.collection(collection).document(doc_id).delete()
    else:
        if event.aggregate_type == "user" and payload.get("real_name") is not None:
            # The app reads both `real_name` (dashboard) and `realName`
            # (profile) from the users doc — keep both in sync.
            payload["realName"] = payload["real_name"]
        payload["_event_type"] = event.event_type
        payload["_event_version"] = event.event_version
        db_client.collection(collection).document(doc_id).set(payload, merge=True)


def process_batch(db: Session, db_client, settings) -> dict:
    """Claim up to batch_size pending events and process them.

    Returns a dict of counts. Events whose backoff has not elapsed are
    skipped (their ``updated_at`` is the last-attempt marker).
    """
    now = datetime.now(timezone.utc)
    events = (
        db.query(OutboxEvent)
        .filter(OutboxEvent.status.in_(["pending", "failed"]))
        .order_by(OutboxEvent.created_at.asc())
        .limit(settings.outbox_batch_size)
        .all()
    )
    results = {"succeeded": 0, "failed": 0, "dead": 0, "skipped": 0}
    for event in events:
        if event.attempts > 0 and event.updated_at is not None:
            last = event.updated_at
            if last.tzinfo is None:
                last = last.replace(tzinfo=timezone.utc)
            if (now - last).total_seconds() < backoff_seconds(event.attempts):
                results["skipped"] += 1
                continue
        event.status = "processing"
        db.commit()
        try:
            project_event(db_client, event, db)
        except Exception as exc:  # noqa: BLE001 - record, don't crash the loop
            event.attempts += 1
            event.last_error = str(exc)[:1000]
            if event.attempts >= settings.outbox_max_attempts:
                event.status = "dead"
                results["dead"] += 1
                logger.error("Outbox event %s dead after %d attempts: %s", event.id, event.attempts, exc)
            else:
                event.status = "failed"
                results["failed"] += 1
                logger.warning("Outbox event %s failed (attempt %d): %s", event.id, event.attempts, exc)
            db.commit()
            continue
        event.status = "succeeded"
        event.processed_at = now
        db.commit()
        results["succeeded"] += 1
    return results


def update_sync_status(db: Session) -> None:
    counts = {
        row[0]: row[1]
        for row in db.query(OutboxEvent.status, func.count()).group_by(OutboxEvent.status).all()
    }
    last_success = (
        db.query(func.max(OutboxEvent.processed_at))
        .filter(OutboxEvent.status == "succeeded")
        .scalar()
    )
    last_error = (
        db.query(OutboxEvent.last_error)
        .filter(OutboxEvent.status == "dead")
        .order_by(OutboxEvent.updated_at.desc())
        .first()
    )
    row = db.query(SyncStatus).filter_by(target=TARGET).first()
    if row is None:
        row = SyncStatus(target=TARGET)
        db.add(row)
    row.pending_count = counts.get("pending", 0) + counts.get("failed", 0)
    row.succeeded_count = counts.get("succeeded", 0)
    row.failed_count = counts.get("dead", 0)
    row.last_success_at = last_success
    row.last_error = last_error[0] if last_error else None
    db.commit()


def get_monitoring_stats(db: Session) -> dict:
    counts = {
        row[0]: row[1]
        for row in db.query(OutboxEvent.status, func.count()).group_by(OutboxEvent.status).all()
    }
    oldest = (
        db.query(func.min(OutboxEvent.created_at))
        .filter(OutboxEvent.status == "pending")
        .scalar()
    )
    now = datetime.now(timezone.utc)
    oldest_age = None
    if oldest is not None:
        if oldest.tzinfo is None:
            oldest = oldest.replace(tzinfo=timezone.utc)
        oldest_age = (now - oldest).total_seconds()
    last_success = (
        db.query(func.max(OutboxEvent.processed_at))
        .filter(OutboxEvent.status == "succeeded")
        .scalar()
    )
    return {
        "pending": counts.get("pending", 0),
        "failed": counts.get("failed", 0),
        "succeeded": counts.get("succeeded", 0),
        "dead": counts.get("dead", 0),
        "oldest_pending_age_seconds": oldest_age,
        "last_successful_sync": last_success,
    }


def run_forever() -> None:
    settings = get_settings()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    app = init_firebase()
    if app is None:
        logger.warning("Firebase not configured — worker will idle; events stay pending.")
    from firebase_admin import firestore as firestore_admin

    db_client = firestore_admin.client(app=app) if app is not None else None
    logger.info("Outbox worker started (poll every %ss)", settings.outbox_poll_interval_seconds)
    while True:
        db = SessionLocal()
        try:
            if db_client is None:
                time.sleep(settings.outbox_poll_interval_seconds)
                continue
            results = process_batch(db, db_client, settings)
            if any(results.values()):
                logger.info("Batch processed: %s", results)
            update_sync_status(db)
        except Exception:  # noqa: BLE001 - worker must not die on a bad batch
            logger.exception("Worker batch error")
        finally:
            db.close()
        time.sleep(settings.outbox_poll_interval_seconds)


if __name__ == "__main__":
    run_forever()
