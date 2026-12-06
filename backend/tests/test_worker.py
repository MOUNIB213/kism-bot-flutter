"""Worker projection-gap tests (gap 3): streams vs classes, message
subcollections, and notification outbox events.

Uses a fake Firestore client that supports subcollections
(``chats/{id}/messages``) and ``where(...).stream()`` queries over the
``streams`` collection, mirroring the firebase-admin surface the worker
uses.
"""

from __future__ import annotations

from datetime import datetime, timezone

from app.models import (
    Conversation,
    Grade,
    Message,
    OutboxEvent,
    Student,
    Teacher,
    User,
    UserIdentity,
)
from app.outbox import publish
from tests.conftest import auth_as, make_student, make_teacher, make_user
from worker import COLLECTIONS, process_batch, project_event


class FakeFirestore:
    """In-memory Firestore stand-in. ``store`` maps full document paths
    (``"streams/1"``, ``"chats/2/messages/5"``) to their data dicts."""

    def __init__(self):
        self.store: dict[str, dict] = {}

    def collection(self, name):
        return _FakeCollection(self, name)


class _FakeCollection:
    def __init__(self, db, name, where=None):
        self.db = db
        self.name = name
        self._where = where

    def document(self, doc_id):
        return _FakeDoc(self.db, f"{self.name}/{doc_id}")

    def where(self, field, op, value):
        assert op == "==", "fake only supports =="
        return _FakeCollection(self.db, self.name, where=(field, value))

    def stream(self):
        # Only direct children of this collection, in insertion order.
        for path, data in list(self.db.store.items()):
            if path.startswith(self.name + "/") and "/" not in path[len(self.name) + 1:]:
                if self._where is not None:
                    field, value = self._where
                    if data.get(field) != value:
                        continue
                yield _FakeSnapshot(self.db, path)


class _FakeSnapshot:
    def __init__(self, db, path):
        self.db = db
        self.path = path
        self.exists = path in db.store
        self.reference = _FakeDoc(db, path)

    def to_dict(self):
        return dict(self.db.store.get(self.path, {}))


class _FakeDoc:
    def __init__(self, db, path):
        self.db = db
        self.path = path

    def set(self, payload, merge=False):
        if merge:
            self.db.store[self.path] = {**self.db.store.get(self.path, {}), **payload}
        else:
            self.db.store[self.path] = dict(payload)

    def delete(self):
        self.db.store.pop(self.path, None)

    def collection(self, name):
        return _FakeCollection(self.db, f"{self.path}/{name}")

    def get(self):
        return _FakeSnapshot(self.db, self.path)


def _settings(batch_size=50, max_attempts=5):
    class S:
        outbox_batch_size = batch_size
        outbox_max_attempts = max_attempts

    return S()


def _order_events(db):
    """Stamp pending events with increasing created_at (by id).

    SQLite timestamps have 1-second resolution, so events published in
    one commit would otherwise tie on created_at and process_batch's
    ordering would be undefined. Production Postgres has microsecond
    resolution; this only pins the order down for tests.
    """
    from datetime import timedelta

    base = datetime(2026, 12, 6, 12, 0, 0, tzinfo=timezone.utc)
    rows = db.query(OutboxEvent).order_by(OutboxEvent.id.asc()).all()
    for i, row in enumerate(rows):
        row.created_at = base + timedelta(seconds=i)
    db.commit()


# ---------------------------------------------------------------- (a) streams vs classes
def test_class_event_projects_to_streams_collection_not_classes(db):
    assert COLLECTIONS["class"] == "streams"
    publish(db, aggregate_type="class", aggregate_id=1, event_type="class.created",
            payload={"id": 1, "name": "علوم تجريبية"})
    db.commit()
    fake = FakeFirestore()
    results = process_batch(db, fake, _settings())
    assert results["succeeded"] == 1
    assert fake.store["streams/1"]["name"] == "علوم تجريبية"
    assert not any(k.startswith("classes/") for k in fake.store)


def test_class_deleted_removes_stream_doc(db):
    publish(db, aggregate_type="class", aggregate_id=1, event_type="class.created",
            payload={"id": 1, "name": "علوم تجريبية"})
    publish(db, aggregate_type="class", aggregate_id=1, event_type="class.deleted",
            payload={"id": 1, "name": "علوم تجريبية"})
    db.commit()
    _order_events(db)
    fake = FakeFirestore()
    process_batch(db, fake, _settings())
    assert "streams/1" not in fake.store


def test_subject_created_updates_stream_subjects_array(db):
    publish(db, aggregate_type="class", aggregate_id=1, event_type="class.created",
            payload={"id": 1, "name": "علوم تجريبية"})
    publish(db, aggregate_type="subject", aggregate_id=10, event_type="subject.created",
            payload={"id": 10, "name": "رياضيات", "stream": "علوم تجريبية"})
    publish(db, aggregate_type="subject", aggregate_id=11, event_type="subject.created",
            payload={"id": 11, "name": "فيزياء", "stream": "علوم تجريبية"})
    db.commit()
    _order_events(db)
    fake = FakeFirestore()
    results = process_batch(db, fake, _settings())
    assert results["succeeded"] == 3
    assert fake.store["streams/1"]["subjects"] == ["رياضيات", "فيزياء"]
    # No stray top-level subject docs when the stream is known.
    assert "subjects/10" not in fake.store
    assert "subjects/11" not in fake.store


def test_subject_deleted_removes_it_from_stream_subjects_array(db):
    publish(db, aggregate_type="class", aggregate_id=1, event_type="class.created",
            payload={"id": 1, "name": "علوم تجريبية"})
    publish(db, aggregate_type="subject", aggregate_id=10, event_type="subject.created",
            payload={"id": 10, "name": "رياضيات", "stream": "علوم تجريبية"})
    publish(db, aggregate_type="subject", aggregate_id=10, event_type="subject.deleted",
            payload={"id": 10, "name": "رياضيات", "stream": "علوم تجريبية"})
    db.commit()
    _order_events(db)
    fake = FakeFirestore()
    process_batch(db, fake, _settings())
    assert fake.store["streams/1"]["subjects"] == []


def test_subject_without_stream_falls_back_to_subjects_collection(db):
    # Subjects created via /subjects carry no stream: keep the old
    # top-level projection so the event is still projected somewhere.
    publish(db, aggregate_type="subject", aggregate_id=9, event_type="subject.created",
            payload={"id": 9, "name": "تاريخ"})
    db.commit()
    fake = FakeFirestore()
    process_batch(db, fake, _settings())
    assert fake.store["subjects/9"]["name"] == "تاريخ"


# ---------------------------------------------------------------- (b) message subcollections
def _make_chat_with_message(db):
    sender = make_user(db, role="teacher", email="sender@test.local", real_name="أستاذ")
    db.add(UserIdentity(user_id=sender.id, provider="firebase",
                        provider_user_id="test-firebase-uid-sender"))
    conv = Conversation(title="chat", is_group=False, created_by_id=sender.id)
    db.add(conv)
    db.flush()
    msg = Message(conversation_id=conv.id, sender_id=sender.id, body="مرحبا أستاذ")
    db.add(msg)
    db.commit()
    db.refresh(msg)
    return conv, msg


def test_message_projects_to_chat_subcollection(db):
    conv, msg = _make_chat_with_message(db)
    publish(db, aggregate_type="message", aggregate_id=msg.id, event_type="message.created",
            payload={"id": msg.id, "conversation_id": conv.id, "sender_id": msg.sender_id})
    db.commit()
    fake = FakeFirestore()
    results = process_batch(db, fake, _settings())
    assert results["succeeded"] == 1
    key = f"chats/{conv.id}/messages/{msg.id}"
    assert key in fake.store, fake.store
    doc = fake.store[key]
    assert doc["text"] == "مرحبا أستاذ"
    assert doc["senderUid"] == "test-firebase-uid-sender"
    assert doc["readBy"] == ["test-firebase-uid-sender"]
    assert isinstance(doc["createdAt"], datetime)
    # Nothing lands in a top-level messages collection.
    assert not any(k.startswith("messages/") for k in fake.store)


def test_message_deleted_removes_subcollection_doc(db):
    conv, msg = _make_chat_with_message(db)
    publish(db, aggregate_type="message", aggregate_id=msg.id, event_type="message.created",
            payload={"id": msg.id, "conversation_id": conv.id, "sender_id": msg.sender_id})
    publish(db, aggregate_type="message", aggregate_id=msg.id, event_type="message.deleted",
            payload={"id": msg.id, "conversation_id": conv.id, "sender_id": msg.sender_id})
    db.commit()
    _order_events(db)
    fake = FakeFirestore()
    process_batch(db, fake, _settings())
    assert f"chats/{conv.id}/messages/{msg.id}" not in fake.store


def test_message_event_without_conversation_id_fails(db):
    publish(db, aggregate_type="message", aggregate_id=1, event_type="message.created",
            payload={"id": 1, "sender_id": 1})
    db.commit()
    fake = FakeFirestore()
    results = process_batch(db, fake, _settings())
    assert results["failed"] == 1
    assert db.query(OutboxEvent).first().status == "failed"


# ---------------------------------------------------------------- (c) notifications
def test_notification_create_publishes_outbox_event(client, db):
    admin = make_user(db, role="admin", email="admin@test.local")
    target = make_user(db, role="student", email="s@test.local")
    auth_as(client, admin, ["admin"])
    r = client.post("/api/v1/notifications", json={
        "user_id": target.id, "title": "ملف جديد", "body": "x", "kind": "info",
    })
    assert r.status_code == 201, r.text
    events = db.query(OutboxEvent).filter_by(aggregate_type="notification").all()
    assert len(events) == 1
    assert events[0].event_type == "notification.created"
    assert events[0].payload["user_id"] == target.id
    assert events[0].payload["title"] == "ملف جديد"


def test_notification_event_projects_to_file_notifications(db):
    """Notifications project to the `fileNotifications` collection in the
    v3.1 shape the admin screen reads — the app never reads a
    `notifications` collection, so the old target left the admin list
    permanently empty."""
    assert COLLECTIONS["notification"] == "notifications"  # registry only
    publish(db, aggregate_type="notification", aggregate_id=3, event_type="notification.created",
            payload={"id": 3, "user_id": 7, "title": "ملف جديد", "body": "راجع الملف",
                     "kind": "file", "payload": {"fileId": "42", "fromUid": "firebase-sender"}})
    db.commit()
    fake = FakeFirestore()
    results = process_batch(db, fake, _settings())
    assert results["succeeded"] == 1
    doc = fake.store["fileNotifications/3"]
    assert doc["fileTitle"] == "ملف جديد"
    assert doc["type"] == "file"
    assert doc["message"] == "راجع الملف"
    assert doc["fileId"] == "42"
    assert doc["fromUid"] == "firebase-sender"
    assert doc["read"] is False
    assert not any(k.startswith("notifications/") for k in fake.store)


def test_unmapped_aggregate_raises(db):
    event = OutboxEvent(aggregate_type="nope", aggregate_id=1,
                        event_type="nope.created", payload={"id": 1},
                        idempotency_key="test-nope-1", status="pending")
    import pytest

    with pytest.raises(ValueError, match="No Firestore collection mapped"):
        project_event(FakeFirestore(), event)


# ---------------------------------------------------------------- projection read shapes
# (coordinator follow-ups: the worker must project what the app reads —
# camelCase Uids/names, not raw Postgres ids and snake_case keys)
def _make_grade(db):
    student_user = make_user(db, role="student", email="stu@test.local", real_name="تلميذ")
    db.add(UserIdentity(user_id=student_user.id, provider="firebase",
                        provider_user_id="firebase-student-uid"))
    teacher_user = make_user(db, role="teacher", email="teach@test.local", real_name="أستاذ")
    db.add(UserIdentity(user_id=teacher_user.id, provider="firebase",
                        provider_user_id="firebase-teacher-uid"))
    student = make_student(db, student_user, stream="علوم تجريبية")
    teacher = make_teacher(db, teacher_user, subject="رياضيات")
    grade = Grade(student_id=student.id, teacher_id=teacher.id, subject="رياضيات",
                  exam_title="فرض 1", score=15, max_score=20)
    db.add(grade)
    db.commit()
    db.refresh(grade)
    return grade


def test_grade_projects_enriched_camelcase_doc(db):
    """The app filters grades by studentUid/teacherUid and displays
    studentName/teacherName/examTitle — a verbatim snake_case payload
    matched no query, so students saw no grades at all."""
    grade = _make_grade(db)
    publish(db, aggregate_type="grade", aggregate_id=grade.id, event_type="grade.created",
            payload={"id": grade.id, "student_id": grade.student_id, "subject": "رياضيات",
                     "exam_title": "فرض 1", "score": 15, "max_score": 20})
    db.commit()
    fake = FakeFirestore()
    results = process_batch(db, fake, _settings())
    assert results["succeeded"] == 1
    doc = fake.store[f"grades/{grade.id}"]
    assert doc["studentUid"] == "firebase-student-uid"
    assert doc["teacherUid"] == "firebase-teacher-uid"
    assert doc["studentName"] == "تلميذ"
    assert doc["teacherName"] == "أستاذ"
    assert doc["examTitle"] == "فرض 1"
    assert doc["score"] == 15
    assert doc["stream"] == "علوم تجريبية"
    assert isinstance(doc["createdAt"], datetime)


def test_grade_without_session_maps_keys():
    """Payload-only projection (no DB session) still maps snake_case
    keys to the camelCase names the UI reads."""
    event = OutboxEvent(aggregate_type="grade", aggregate_id=4, event_type="grade.created",
                        payload={"id": 4, "student_id": 2, "subject": "رياضيات",
                                 "exam_title": "فرض", "score": 12, "max_score": 20},
                        idempotency_key="test-grade-4", status="pending")
    fake = FakeFirestore()
    project_event(fake, event)
    assert fake.store["grades/4"]["examTitle"] == "فرض"
    assert fake.store["grades/4"]["score"] == 12


def test_conversation_projects_participant_uids(db):
    """The app queries chats by participantUids (Firebase uids); the
    outbox payload carries Postgres participant_ids, which matched
    nothing."""
    a = make_user(db, role="student", email="a@test.local", real_name="أ")
    db.add(UserIdentity(user_id=a.id, provider="firebase", provider_user_id="firebase-a"))
    b = make_user(db, role="teacher", email="b@test.local", real_name="ب")
    db.add(UserIdentity(user_id=b.id, provider="firebase", provider_user_id="firebase-b"))
    db.commit()
    publish(db, aggregate_type="conversation", aggregate_id=5, event_type="conversation.created",
            payload={"id": 5, "title": None, "is_group": False, "created_by_id": a.id,
                     "participant_ids": [a.id, b.id]})
    db.commit()
    fake = FakeFirestore()
    process_batch(db, fake, _settings())
    doc = fake.store["chats/5"]
    assert doc["participantUids"] == ["firebase-a", "firebase-b"]
    assert "participant_ids" not in doc


def test_notification_read_marks_file_notification_read(db):
    publish(db, aggregate_type="notification", aggregate_id=3, event_type="notification.created",
            payload={"id": 3, "user_id": 7, "title": "ملف جديد", "body": "راجع الملف",
                     "kind": "file", "payload": {"fileId": "42", "fromUid": "firebase-sender"}})
    publish(db, aggregate_type="notification", aggregate_id=3, event_type="notification.updated",
            payload={"id": 3, "read": True})
    db.commit()
    _order_events(db)
    fake = FakeFirestore()
    process_batch(db, fake, _settings())
    assert fake.store["fileNotifications/3"]["read"] is True
    assert fake.store["fileNotifications/3"]["fileTitle"] == "ملف جديد"


def test_user_updated_aliases_real_name(db):
    """The app reads both `real_name` (dashboard) and `realName`
    (profile) from the users doc — the projection keeps both in sync."""
    publish(db, aggregate_type="user", aggregate_id=9, event_type="user.updated",
            payload={"id": 9, "status": "ok", "real_name": "منيب", "stream": "علوم تجريبية"})
    db.commit()
    fake = FakeFirestore()
    process_batch(db, fake, _settings())
    doc = fake.store["users/9"]
    assert doc["realName"] == "منيب"
    assert doc["real_name"] == "منيب"
    assert doc["stream"] == "علوم تجريبية"
