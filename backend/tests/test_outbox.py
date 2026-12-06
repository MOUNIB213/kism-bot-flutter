"""Outbox + sync worker tests, and file metadata validation."""

from __future__ import annotations

from app.models import OutboxEvent
from app.outbox import publish
from tests.conftest import auth_as, make_student, make_teacher, make_user
from worker import COLLECTIONS, backoff_seconds, get_monitoring_stats, process_batch


class FakeFirestore:
    """Minimal in-memory stand-in for the Firestore client."""

    def __init__(self, fail_times: int = 0):
        self.store: dict[str, dict] = {}
        self.fail_times = fail_times
        self.calls = 0

    def collection(self, name):
        return _FakeCollection(self, name)


class _FakeCollection:
    def __init__(self, db, name):
        self.db = db
        self.name = name

    def document(self, doc_id):
        return _FakeDoc(self.db, self.name, doc_id)


class _FakeDoc:
    def __init__(self, db, collection, doc_id):
        self.db = db
        self.collection = collection
        self.doc_id = doc_id

    def set(self, payload, merge=False):
        self.db.calls += 1
        if self.db.calls <= self.db.fail_times:
            raise RuntimeError("firestore unavailable")
        self.db.store[f"{self.collection}/{self.doc_id}"] = payload

    def delete(self):
        self.db.calls += 1
        if self.db.calls <= self.db.fail_times:
            raise RuntimeError("firestore unavailable")
        self.db.store.pop(f"{self.collection}/{self.doc_id}", None)


def _settings(batch_size=50, max_attempts=5):
    class S:
        outbox_batch_size = batch_size
        outbox_max_attempts = max_attempts

    return S()


def test_idempotent_outbox_replay_does_not_duplicate(db):
    e1 = publish(db, aggregate_type="grade", aggregate_id=1, event_type="grade.created",
                 payload={"id": 1}, idempotency_key="grade:1:created")
    db.commit()
    assert e1 is not None
    e2 = publish(db, aggregate_type="grade", aggregate_id=1, event_type="grade.created",
                 payload={"id": 1}, idempotency_key="grade:1:created")
    assert e2 is None  # duplicate replay swallowed
    assert db.query(OutboxEvent).count() == 1


def test_default_key_does_not_swallow_repeated_updates(db):
    # Gap 4: two distinct updates of one aggregate (same event_type
    # and version) must yield two rows — the old default key
    # "<type>:<id>:<event>:v<version>" collided and dropped the second.
    e1 = publish(db, aggregate_type="grade", aggregate_id=1, event_type="grade.updated",
                 payload={"id": 1, "score": 14})
    db.commit()
    assert e1 is not None
    e2 = publish(db, aggregate_type="grade", aggregate_id=1, event_type="grade.updated",
                 payload={"id": 1, "score": 16})
    db.commit()
    assert e2 is not None
    assert e1.idempotency_key != e2.idempotency_key
    rows = db.query(OutboxEvent).filter_by(aggregate_type="grade").all()
    assert len(rows) == 2
    assert {r.payload["score"] for r in rows} == {14, 16}


def test_explicit_key_replay_with_different_payload_still_dedupes(db):
    # An explicit caller-supplied key still dedupes a genuine replay,
    # even when the replayed payload differs.
    e1 = publish(db, aggregate_type="grade", aggregate_id=1, event_type="grade.updated",
                 payload={"id": 1, "score": 14}, idempotency_key="grade:1:updated")
    db.commit()
    assert e1 is not None
    e2 = publish(db, aggregate_type="grade", aggregate_id=1, event_type="grade.updated",
                 payload={"id": 1, "score": 99}, idempotency_key="grade:1:updated")
    assert e2 is None
    assert db.query(OutboxEvent).count() == 1
    assert db.query(OutboxEvent).first().payload["score"] == 14


def test_grade_create_publishes_outbox_event(client, db):
    teacher = make_user(db, role="teacher", email="t@test.local")
    make_teacher(db, teacher)
    s1 = make_user(db, role="student", email="s1@test.local")
    st1 = make_student(db, s1)
    auth_as(client, teacher, ["teacher"])
    r = client.post("/api/v1/grades", json={
        "student_id": st1.id, "subject": "رياضيات",
        "exam_title": "فرض 1", "score": 14, "max_score": 20,
    })
    assert r.status_code == 201
    events = db.query(OutboxEvent).filter_by(aggregate_type="grade").all()
    assert len(events) == 1
    assert events[0].status == "pending"
    assert events[0].event_version == 1


def test_worker_projects_event_to_firestore(db):
    publish(db, aggregate_type="grade", aggregate_id=42, event_type="grade.created",
            payload={"id": 42, "subject": "رياضيات", "score": 14})
    db.commit()
    fake = FakeFirestore()
    results = process_batch(db, fake, _settings())
    assert results["succeeded"] == 1
    assert fake.store["grades/42"]["subject"] == "رياضيات"
    assert db.query(OutboxEvent).first().status == "succeeded"


def test_worker_retries_then_dead_letters(db):
    publish(db, aggregate_type="grade", aggregate_id=7, event_type="grade.created",
            payload={"id": 7})
    db.commit()
    fake = FakeFirestore(fail_times=100)
    settings = _settings(max_attempts=3)
    for _ in range(5):
        # backoff would delay retries; reset updated_at to force immediate retry
        ev = db.query(OutboxEvent).first()
        from datetime import datetime, timezone, timedelta

        ev.updated_at = datetime.now(timezone.utc) - timedelta(hours=1)
        db.commit()
        process_batch(db, fake, settings)
    ev = db.query(OutboxEvent).first()
    assert ev.status == "dead"
    assert ev.attempts == 3


def test_worker_backoff():
    assert backoff_seconds(0) == 1
    assert backoff_seconds(1) == 2
    assert backoff_seconds(10) == 300  # capped


def test_monitoring_stats(db):
    publish(db, aggregate_type="grade", aggregate_id=1, event_type="grade.created", payload={"id": 1})
    publish(db, aggregate_type="grade", aggregate_id=2, event_type="grade.created", payload={"id": 2})
    db.commit()
    stats = get_monitoring_stats(db)
    assert stats["pending"] == 2
    assert stats["succeeded"] == 0
    assert stats["oldest_pending_age_seconds"] is not None
    assert stats["oldest_pending_age_seconds"] >= 0


def test_collections_cover_all_aggregates():
    for agg in ["user", "student", "teacher", "class", "subject", "grade",
                "lesson", "announcement", "file", "message", "notification",
                "config", "conversation"]:
        assert agg in COLLECTIONS


def test_file_metadata_validation(client, db):
    teacher = make_user(db, role="teacher", email="t@test.local")
    make_teacher(db, teacher)
    auth_as(client, teacher, ["teacher"])
    base = {"subject": "رياضيات", "title": "درس 1", "file_id": "BQAC123"}

    # bad category
    r = client.post("/api/v1/files", json={**base, "category": "nope"})
    assert r.status_code == 422
    # disallowed mime
    r = client.post("/api/v1/files", json={**base, "mime_type": "application/x-msdownload"})
    assert r.status_code == 422
    # too large
    r = client.post("/api/v1/files", json={**base, "size_bytes": 999_000_000})
    assert r.status_code == 422
    # score-style happy path
    r = client.post("/api/v1/files", json={**base, "mime_type": "application/pdf", "size_bytes": 1024})
    assert r.status_code == 201, r.text
    # duplicate file_id rejected
    r = client.post("/api/v1/files", json={**base, "mime_type": "application/pdf"})
    assert r.status_code == 409


def test_grade_score_cannot_exceed_max(client, db):
    teacher = make_user(db, role="teacher", email="t@test.local")
    make_teacher(db, teacher)
    s1 = make_user(db, role="student", email="s1@test.local")
    st1 = make_student(db, s1)
    auth_as(client, teacher, ["teacher"])
    r = client.post("/api/v1/grades", json={
        "student_id": st1.id, "subject": "رياضيات",
        "exam_title": "فرض 1", "score": 25, "max_score": 20,
    })
    assert r.status_code == 422
