"""Backend <-> client API contract tests (ecosystem v4 fix).

Every route the Flutter app (``kism_app/lib/services/api_service.dart``
— ``_backendUri`` prepends ``/api/v1``) and the Telegram bot
(``kism_bot_client.py`` typed helpers + ``kism.bot`` ``backend_write``
calls) call must exist under ``/api/v1`` and answer non-404 to a real
authenticated caller. A 2xx is expected with a valid body; a 4xx on
validation is acceptable proof the route exists — 404/405 is not.

Also covers: service-token auth (valid / wrong / unset), the new
routes' happy paths + outbox events, and RBAC (a student cannot do
admin writes).

Auth note: most tests override ``get_current_user`` via ``auth_as``
(role tests). Service-token tests use the REAL dependency (no
override) with a ``Bearer`` header, so they exercise ``auth.py``.
"""

from __future__ import annotations

import os
import sqlite3
import subprocess
import sys

import pytest

from app.config import get_settings
from app.models import (
    Class,
    ConversationParticipant,
    Notification,
    OutboxEvent,
    Student,
    Subject,
    UserIdentity,
)
from tests.conftest import auth_as, make_student, make_teacher, make_user
from worker import project_event

SERVICE_TOKEN = "test-service-token-not-a-real-secret"


@pytest.fixture()
def service_token():
    """Configure a service token for the test, then restore."""
    settings = get_settings()
    old = settings.backend_service_token
    settings.backend_service_token = SERVICE_TOKEN
    yield SERVICE_TOKEN
    settings.backend_service_token = old


def svc_headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture()
def seed(db):
    """Admin + teacher (with Firebase identity) + student + grade +
    announcement + stream + subject, shared by the contract tests."""
    admin = make_user(db, role="admin", email="admin@c.local", real_name="Admin")
    teacher_user = make_user(db, role="teacher", email="teacher@c.local", real_name="أستاذ الرياضيات")
    make_teacher(db, teacher_user, subject="رياضيات")
    db.add(UserIdentity(user_id=teacher_user.id, provider="firebase", provider_user_id="firebase-teacher-uid"))
    student_user = make_user(db, role="student", email="student@c.local", real_name="تلميذ")
    student = make_student(db, student_user)
    klass = Class(name="علوم تجريبية", stream="علوم تجريبية")
    db.add(klass)
    db.add(Subject(name="رياضيات", stream="علوم تجريبية"))
    db.commit()
    db.refresh(klass)
    return {
        "admin": admin, "teacher": teacher_user, "student": student_user,
        "student_profile": student, "stream": klass,
    }


def _grade_body(student_profile_id: int) -> dict:
    return {"student_id": student_profile_id, "subject": "رياضيات",
            "exam_title": "فرض 1", "score": 15, "max_score": 20}


# ---------------------------------------------------------------- enumeration
def test_every_client_route_exists_under_api_v1(client, db, seed):
    """The full route surface the Flutter app + bot call (enumerated
    from api_service.dart's contract docstring and kism_bot_client.py).
    Each call asserts non-404 / non-405."""
    admin, teacher, student = seed["admin"], seed["teacher"], seed["student"]
    auth_as(client, admin, ["admin"])

    def check(method: str, path: str, **kw):
        r = getattr(client, method)(path, **kw)
        assert r.status_code not in (404, 405), f"{method} {path} -> {r.status_code}: {r.text[:200]}"
        return r

    # Health (no auth needed, all three spellings).
    assert client.get("/api/v1/health").status_code == 200
    assert client.get("/health").status_code == 200
    assert client.get("/api/health").status_code == 200

    # Users.
    check("get", "/api/v1/users")
    check("get", "/api/v1/users/me")
    check("get", f"/api/v1/users/{student.id}")
    check("post", "/api/v1/users", json={"email": "new@c.local", "real_name": "New", "role": "student"})
    check("patch", f"/api/v1/users/{student.id}", json={"stream": "علوم تجريبية"})
    check("patch", "/api/v1/users/me", json={"realName": "تلميذ محدث"})
    check("post", "/api/v1/users/me/telegram-profile",
          json={"realName": "تلميذ", "role": "student", "stream": "علوم تجريبية",
                "subject": "", "telegramId": 424242})
    check("post", f"/api/v1/users/{student.id}/roles", json={"role": "teacher"})

    # Admin user lifecycle.
    target = make_user(db, role="student", email="target@c.local")
    check("post", f"/api/v1/admin/users/{target.id}/approve", json={"role": "student", "stream": "علوم تجريبية"})
    check("post", f"/api/v1/admin/users/{target.id}/reject", json={})
    check("post", f"/api/v1/admin/users/{target.id}/ban", json={})
    check("post", f"/api/v1/admin/users/{target.id}/unban", json={})
    check("patch", f"/api/v1/admin/users/{target.id}", json={"subject": "رياضيات"})
    check("get", "/api/v1/admin/sync-status")
    check("get", "/api/v1/admin/audit-logs")

    # Grades / announcements / files / lessons.
    auth_as(client, teacher, ["teacher"])
    r = check("post", "/api/v1/grades", json=_grade_body(seed["student_profile"].id))
    grade_id = r.json()["id"]
    check("get", "/api/v1/grades")
    check("get", "/api/v1/grades/mine")  # teacher has no student profile -> []
    check("delete", f"/api/v1/grades/{grade_id}")
    r = check("post", "/api/v1/announcements",
              json={"title": "إعلان", "body": "نص", "target_type": "all", "target_ids": []})
    ann_id = r.json()["id"]
    check("get", "/api/v1/announcements")
    check("delete", f"/api/v1/announcements/{ann_id}")
    check("post", "/api/v1/files",
          json={"subject": "رياضيات", "title": "درس", "file_id": "BQAC1",
                "storage_msg_id": 1, "file_name": "d.pdf", "category": "shared"})
    check("get", "/api/v1/files")
    check("post", "/api/v1/lessons", json={"title": "درس 1", "body": "نص"})
    check("get", "/api/v1/lessons")

    # Teachers.
    auth_as(client, admin, ["admin"])
    fresh = make_user(db, role="teacher", email="fresh@c.local")
    r = check("post", "/api/v1/teachers", json={"user_id": fresh.id, "subject": "فيزياء"})
    teacher_id = r.json()["id"]
    check("get", "/api/v1/teachers")
    check("delete", f"/api/v1/teachers/{teacher_id}")
    check("post", "/api/v1/teachers/sync",
          json={"name": "أستاذ جديد", "subject": "فيزياء", "stream": "علوم تجريبية",
                "telegramId": 777001})

    # Config / channels.
    check("post", "/api/v1/config/channels",
          json={"publicTitle": "القناة", "publicInvite": "https://t.me/+a",
                "teachersTitle": "الأساتذة", "teachersInvite": "https://t.me/+b"})
    check("get", "/api/v1/config/channels")

    # Streams + subjects.
    r = check("post", "/api/v1/streams", json={"name": "آداب وفلسفة"})
    stream_id = r.json()["id"]
    check("post", f"/api/v1/streams/{stream_id}/subjects", json={"subject": "فلسفة"})
    check("delete", f"/api/v1/streams/{stream_id}/subjects", params={"subject": "فلسفة"})
    check("delete", f"/api/v1/streams/{stream_id}")

    # Chats (admin opens a chat with the teacher).
    r = check("post", "/api/v1/chats", json={"teacherUid": "firebase-teacher-uid", "teacherName": "أستاذ الرياضيات"})
    chat_id = r.json()["id"]
    assert r.json()["chat_id"] == chat_id
    check("get", "/api/v1/chats")
    check("get", f"/api/v1/chats/{chat_id}/messages")
    check("post", f"/api/v1/chats/{chat_id}/messages", json={"text": "مرحبا أستاذ"})
    check("post", f"/api/v1/chats/{chat_id}/read", json={})

    # Conversations (same storage, legacy prefix).
    check("get", "/api/v1/conversations")
    check("get", f"/api/v1/conversations/{chat_id}/messages")

    # Notifications.
    r = check("post", "/api/v1/notifications", json={"user_id": admin.id, "title": "ملف جديد", "body": "x"})
    notif_id = r.json()["id"]
    check("get", "/api/v1/notifications")
    check("post", f"/api/v1/notifications/{notif_id}/read", json={})
    check("post", "/api/v1/notifications/read-all", json={})

    # Reads.
    check("get", "/api/v1/students")
    check("get", "/api/v1/classes")
    check("get", "/api/v1/subjects")
    check("get", "/api/v1/auth/me")


def test_root_business_paths_are_gone(client, db, seed):
    """The contract is /api/v1 only: root business paths must 404 so a
    client calling the old path fails loudly instead of silently
    hitting a stale route."""
    auth_as(client, seed["admin"], ["admin"])
    for path in ["/users", "/grades", "/teachers", "/streams", "/chats",
                 "/config/channels", "/admin/sync-status"]:
        assert client.get(path).status_code == 404, path


# ---------------------------------------------------------------- service token
def test_service_token_valid_authenticates(client, db, service_token):
    r = client.put("/api/v1/users/999001", json={
        "telegram_id": 999001, "username": "botuser", "real_name": "Bot User",
        "role": "student", "subject": "", "is_banned": 0,
    }, headers=svc_headers(service_token))
    assert r.status_code == 200, r.text
    assert r.json()["roles"] == ["student"]
    ident = db.query(UserIdentity).filter_by(provider="telegram", provider_user_id="999001").first()
    assert ident is not None
    # Second mirror updates the same user (upsert, not duplicate).
    r = client.put("/api/v1/users/999001", json={"telegram_id": 999001, "role": "teacher", "subject": "رياضيات"},
                   headers=svc_headers(service_token))
    assert r.status_code == 200, r.text
    assert r.json()["roles"] == ["teacher"]
    assert db.query(UserIdentity).filter_by(provider="telegram", provider_user_id="999001").count() == 1


def test_service_token_wrong_is_rejected(client, db, service_token):
    # Wrong token: never authenticated. Gap-5 fix: a bad service token
    # is rejected with 401 immediately and never falls through to
    # Firebase verification (which 503s when unconfigured).
    r = client.put("/api/v1/users/999002", json={"telegram_id": 999002},
                   headers=svc_headers("wrong-token"))
    assert r.status_code == 401, r.text
    assert db.query(UserIdentity).filter_by(provider="telegram", provider_user_id="999002").first() is None


def test_service_token_unset_fails_closed(client, db):
    # No token configured at all: any Bearer token is rejected, and a
    # missing header is a plain 401.
    assert get_settings().backend_service_token == ""
    r = client.put("/api/v1/users/999003", json={"telegram_id": 999003},
                   headers=svc_headers("anything"))
    assert r.status_code in (401, 503), r.text
    r = client.put("/api/v1/users/999003", json={"telegram_id": 999003})
    assert r.status_code == 401, r.text


def test_bot_upsert_requires_service_token(client, db, seed, service_token):
    # A human admin (even via dependency override) is NOT the service
    # principal: 401, not 403 — the credential itself is wrong here.
    auth_as(client, seed["admin"], ["admin"])
    r = client.put("/api/v1/users/999004", json={"telegram_id": 999004})
    assert r.status_code == 401, r.text
    auth_as(client, seed["student"], ["student"])
    r = client.put("/api/v1/users/999004", json={"telegram_id": 999004})
    assert r.status_code == 401, r.text


def test_channel_put_requires_service_token(client, db, seed, service_token):
    from app.auth import get_current_user

    auth_as(client, seed["admin"], ["admin"])
    r = client.put("/api/v1/channels/public", json={"chat_id": "-1001", "invite_link": "https://t.me/+x"})
    assert r.status_code == 401, r.text
    # Drop the test override: the service-token call must exercise the
    # REAL get_current_user dependency in auth.py.
    client.app.dependency_overrides.pop(get_current_user, None)
    r = client.put("/api/v1/channels/public",
                   json={"key": "public", "chat_id": "-1001", "invite_link": "https://t.me/+x"},
                   headers=svc_headers(service_token))
    assert r.status_code == 200, r.text
    assert r.json()["value"]["chat_id"] == "-1001"


def test_service_token_can_mirror_grades_files_announcements(client, db, seed, service_token):
    """The bot's other mirror writes authenticate with the service token."""
    h = svc_headers(service_token)
    r = client.post("/api/v1/grades", json=_grade_body(seed["student_profile"].id), headers=h)
    assert r.status_code == 201, r.text
    r = client.post("/api/v1/announcements",
                    json={"title": "t", "body": "b", "target_type": "all", "target_ids": []}, headers=h)
    assert r.status_code == 201, r.text
    r = client.post("/api/v1/files",
                    json={"subject": "رياضيات", "title": "f", "file_id": "BQAC9",
                          "storage_msg_id": 2, "file_name": "f.pdf", "category": "shared"}, headers=h)
    assert r.status_code == 201, r.text


# ---------------------------------------------------------------- RBAC
def test_student_cannot_do_admin_writes(client, db, seed):
    auth_as(client, seed["student"], ["student"])
    target = make_user(db, role="student", email="t2@c.local")
    for method, path, body in [
        ("post", f"/api/v1/admin/users/{target.id}/approve", {}),
        ("post", f"/api/v1/admin/users/{target.id}/reject", {}),
        ("post", f"/api/v1/admin/users/{target.id}/ban", {}),
        ("post", f"/api/v1/admin/users/{target.id}/unban", {}),
        ("patch", f"/api/v1/admin/users/{target.id}", {"status": "ok"}),
        ("post", "/api/v1/teachers/sync", {"name": "x", "subject": "y"}),
        ("post", "/api/v1/streams", {"name": "s"}),
        ("post", "/api/v1/config/channels", {"publicTitle": "x"}),
        ("post", "/api/v1/grades", _grade_body(seed["student_profile"].id)),
    ]:
        r = getattr(client, method)(path, json=body)
        assert r.status_code == 403, f"{method} {path} -> {r.status_code}"
    r = client.delete(f"/api/v1/teachers/1")
    assert r.status_code == 403


# ---------------------------------------------------------------- new routes: happy paths + outbox
def _outbox(db, aggregate_type, event_type):
    return db.query(OutboxEvent).filter_by(
        aggregate_type=aggregate_type, event_type=event_type).all()


def test_admin_reject_unban_and_patch(client, db, seed):
    auth_as(client, seed["admin"], ["admin"])
    target = make_user(db, role="student", email="t3@c.local")
    r = client.post(f"/api/v1/admin/users/{target.id}/reject", json={})
    assert r.status_code == 200 and r.json()["status"] == "rejected"
    assert _outbox(db, "user", "user.updated")
    r = client.post(f"/api/v1/admin/users/{target.id}/ban", json={})
    assert r.json()["status"] == "banned"
    r = client.post(f"/api/v1/admin/users/{target.id}/unban", json={})
    assert r.status_code == 200 and r.json()["status"] == "ok"
    db.refresh(target)
    assert target.is_banned is False
    r = client.patch(f"/api/v1/admin/users/{target.id}",
                     json={"role": "teacher", "subject": "فيزياء"})
    assert r.status_code == 200, r.text
    assert "teacher" in r.json()["roles"]
    assert r.json()["subject"] == "فيزياء"
    # Approve applies role/stream/subject in the same call.
    pending = make_user(db, role="student", email="t4@c.local")
    db.query(type(pending)).filter_by(id=pending.id).update({"status": "pending"})
    db.commit()
    r = client.post(f"/api/v1/admin/users/{pending.id}/approve",
                    json={"role": "teacher", "stream": "علوم تجريبية", "subject": "رياضيات"})
    assert r.status_code == 200 and r.json()["status"] == "ok"
    db.refresh(pending)
    assert pending.stream == "علوم تجريبية"


def test_teacher_sync_create_then_update(client, db, seed):
    auth_as(client, seed["teacher"], ["teacher"])
    body = {"name": "أستاذ الفيزياء", "subject": "فيزياء", "stream": "علوم تجريبية"}
    r = client.post("/api/v1/teachers/sync", json=body)
    assert r.status_code == 200, r.text
    teacher_id = r.json()["id"]
    assert _outbox(db, "teacher", "teacher.created")
    # Same name+subject+stream: update, not a second teacher.
    r = client.post("/api/v1/teachers/sync", json={**body, "telegramId": 555001})
    assert r.status_code == 200, r.text
    assert r.json()["id"] == teacher_id
    assert _outbox(db, "teacher", "teacher.updated")
    ident = db.query(UserIdentity).filter_by(provider="telegram", provider_user_id="555001").first()
    assert ident is not None and ident.user_id == r.json()["user_id"]
    # Delete (soft): gone from the directory.
    auth_as(client, seed["admin"], ["admin"])
    assert client.delete(f"/api/v1/teachers/{teacher_id}").status_code == 204
    assert client.get(f"/api/v1/teachers/{teacher_id}").status_code == 404
    assert _outbox(db, "teacher", "teacher.deleted")


def test_config_channels_roundtrip_and_projection(client, db, seed):
    auth_as(client, seed["admin"], ["admin"])
    body = {"publicTitle": "القناة", "publicInvite": "https://t.me/+a",
            "teachersTitle": "الأساتذة", "teachersInvite": "https://t.me/+b"}
    r = client.post("/api/v1/config/channels", json=body)
    assert r.status_code == 200, r.text
    assert r.json()["value"]["publicTitle"] == "القناة"
    r = client.get("/api/v1/config/channels")
    assert r.json()["value"] == body
    events = _outbox(db, "config", "config.upserted")
    assert len(events) == 1
    # The worker projects the event to Firestore document
    # config/channels (doc id is the key, not the row id).
    store: dict[str, dict] = {}

    class _FakeDoc:
        def __init__(self, key): self.key = key
        def set(self, payload, merge=False): store[self.key] = payload
        def delete(self): store.pop(self.key, None)

    class _FakeCollection:
        def __init__(self, name): self.name = name
        def document(self, doc_id): return _FakeDoc(f"{self.name}/{doc_id}")

    class _FakeFirestore:
        def collection(self, name): return _FakeCollection(name)

    project_event(_FakeFirestore(), events[0])
    assert store["config/channels"]["publicTitle"] == "القناة"
    assert "_doc_id" not in store["config/channels"]


def test_streams_and_subjects(client, db, seed):
    auth_as(client, seed["admin"], ["admin"])
    r = client.post("/api/v1/streams", json={"name": "تقني رياضي"})
    assert r.status_code == 201, r.text
    stream_id = r.json()["id"]
    assert _outbox(db, "class", "class.created")
    assert client.post("/api/v1/streams", json={"name": "تقني رياضي"}).status_code == 409
    r = client.post(f"/api/v1/streams/{stream_id}/subjects", json={"subject": "هندسة"})
    assert r.status_code == 201, r.text
    assert r.json()["stream"] == "تقني رياضي"
    assert _outbox(db, "subject", "subject.created")
    # Adding the same subject again is idempotent (names are global).
    assert client.post(f"/api/v1/streams/{stream_id}/subjects", json={"subject": "هندسة"}).status_code == 200
    assert client.delete(f"/api/v1/streams/{stream_id}/subjects", params={"subject": "هندسة"}).status_code == 204
    assert _outbox(db, "subject", "subject.deleted")
    assert client.delete(f"/api/v1/streams/{stream_id}/subjects", params={"subject": "هندسة"}).status_code == 404
    assert client.delete(f"/api/v1/streams/{stream_id}").status_code == 204
    assert _outbox(db, "class", "class.deleted")


def test_chats_get_or_create_message_read(client, db, seed):
    auth_as(client, seed["student"], ["student"])
    r = client.post("/api/v1/chats", json={"teacherUid": "firebase-teacher-uid", "teacherName": "أستاذ الرياضيات"})
    assert r.status_code == 201, r.text
    chat_id = r.json()["id"]
    # Get-or-create: same chat again.
    r2 = client.post("/api/v1/chats", json={"teacherUid": "firebase-teacher-uid", "teacherName": "أستاذ الرياضيات"})
    assert r2.json()["id"] == chat_id
    r = client.post(f"/api/v1/chats/{chat_id}/messages", json={"text": "مرحبا"})
    assert r.status_code == 201, r.text
    msg_id = r.json()["id"]
    assert _outbox(db, "message", "message.created")
    r = client.post(f"/api/v1/chats/{chat_id}/read", json={})
    assert r.status_code == 200, r.text
    assert r.json()["last_read_message_id"] == msg_id
    part = db.query(ConversationParticipant).filter_by(
        conversation_id=chat_id, user_id=seed["student"].id).first()
    assert part.last_read_message_id == msg_id
    assert part.last_read_at is not None
    # Unknown teacher / self-chat.
    assert client.post("/api/v1/chats", json={"teacherUid": "no-such-uid"}).status_code == 404
    db.add(UserIdentity(user_id=seed["student"].id, provider="firebase", provider_user_id="firebase-student-uid"))
    db.commit()
    assert client.post("/api/v1/chats", json={"teacherUid": "firebase-student-uid"}).status_code == 400
    # A non-participant cannot read or post.
    other = make_user(db, role="student", email="other@c.local")
    auth_as(client, other, ["student"])
    assert client.post(f"/api/v1/chats/{chat_id}/messages", json={"text": "x"}).status_code == 403
    assert client.post(f"/api/v1/chats/{chat_id}/read", json={}).status_code == 403


def test_notifications_read_all(client, db, seed):
    student = seed["student"]
    for i in range(3):
        db.add(Notification(user_id=student.id, title=f"n{i}", kind="file"))
    db.commit()
    auth_as(client, student, ["student"])
    r = client.post("/api/v1/notifications/read-all", json={})
    assert r.status_code == 200, r.text
    assert r.json()["updated"] == 3
    assert db.query(Notification).filter_by(user_id=student.id, read_at=None).count() == 0
    # Second call: nothing left to mark.
    assert client.post("/api/v1/notifications/read-all", json={}).json()["updated"] == 0


def test_patch_users_me_camelcase_and_status_guard(client, db, seed):
    student = seed["student"]
    auth_as(client, student, ["student"])
    r = client.patch("/api/v1/users/me", json={"realName": "اسم جديد", "stream": "آداب وفلسفة"})
    assert r.status_code == 200, r.text
    assert r.json()["real_name"] == "اسم جديد"
    assert r.json()["stream"] == "آداب وفلسفة"
    # A user may not change their own status, even via /me.
    assert client.patch("/api/v1/users/me", json={"status": "ok"}).status_code == 403
    # PATCH /users/{internal id} still works (bot upsert did not break it).
    auth_as(client, seed["admin"], ["admin"])
    r = client.patch(f"/api/v1/users/{student.id}", json={"subject": "تاريخ"})
    assert r.status_code == 200 and r.json()["subject"] == "تاريخ"


def test_telegram_profile_link_and_conflict(client, db, seed):
    student = seed["student"]
    auth_as(client, student, ["student"])
    r = client.post("/api/v1/users/me/telegram-profile",
                    json={"realName": "تلميذ", "role": "student", "telegramId": 31337})
    assert r.status_code == 200, r.text
    assert r.json()["real_name"] == "تلميذ"
    ident = db.query(UserIdentity).filter_by(provider="telegram", provider_user_id="31337").first()
    assert ident is not None and ident.user_id == student.id
    # Another user cannot claim the same Telegram id.
    other = make_user(db, role="student", email="other2@c.local")
    auth_as(client, other, ["student"])
    r = client.post("/api/v1/users/me/telegram-profile",
                    json={"realName": "آخر", "role": "student", "telegramId": 31337})
    assert r.status_code == 409, r.text
    # Role escalation via this endpoint is ignored, never applied.
    r = client.post("/api/v1/users/me/telegram-profile",
                    json={"realName": "آخر", "role": "admin", "telegramId": 31338})
    assert r.status_code == 200, r.text
    assert "admin" not in r.json()["roles"]


def test_bot_upsert_ban_toggle(client, db, service_token):
    h = svc_headers(service_token)
    r = client.put("/api/v1/users/777777", json={"telegram_id": 777777, "real_name": "U", "role": "student"},
                   headers=h)
    assert r.status_code == 200 and r.json()["status"] == "ok"
    r = client.put("/api/v1/users/777777", json={"telegram_id": 777777, "is_banned": 1}, headers=h)
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "banned"
    r = client.put("/api/v1/users/777777", json={"telegram_id": 777777, "is_banned": 0}, headers=h)
    assert r.json()["status"] == "ok"
    # Body/path telegram id mismatch.
    assert client.put("/api/v1/users/777777", json={"telegram_id": 888888}, headers=h).status_code == 400


# ---------------------------------------------------------------- gap fix (v4):
# Flutter exact payloads (gap 1). Each test posts the precise JSON
# the Flutter services send (see kism_app/test/
# contract_payloads_test.dart, the mirror image) and asserts the
# backend accepts it; the old (pre-fix) bodies are pinned as 422s
# so a regression fails loudly instead of silently dropping fields.
def _flutter_grade_body(student_user_id: int) -> dict:
    """GradesService.addGrade with a numeric studentUid (the `users`
    projection doc id = backend user id)."""
    return {"studentUserId": student_user_id, "subject": "رياضيات",
            "exam_title": "فرض 1", "score": 15, "max_score": 20}


def test_flutter_grade_body_by_user_id(client, db, seed):
    auth_as(client, seed["teacher"], ["teacher"])
    # The student has a Student profile in the seed; the grade lands
    # on it.
    r = client.post("/api/v1/grades", json=_flutter_grade_body(seed["student"].id))
    assert r.status_code == 201, r.text
    assert r.json()["student_id"] == seed["student_profile"].id
    assert r.json()["subject"] == "رياضيات"
    assert r.json()["exam_title"] == "فرض 1"
    assert r.json()["score"] == 15
    assert r.json()["max_score"] == 20


def test_flutter_grade_body_by_firebase_uid_and_auto_profile(client, db, seed):
    # A user with NO Student profile yet: the profile is created
    # from the user row (stream copied) instead of failing.
    plain = make_user(db, role="student", email="plain@c.local", real_name="بلا ملف")
    db.add(UserIdentity(user_id=plain.id, provider="firebase", provider_user_id="firebase-plain-uid"))
    db.commit()
    assert db.query(Student).filter_by(user_id=plain.id).first() is None
    auth_as(client, seed["teacher"], ["teacher"])
    r = client.post("/api/v1/grades", json={
        "studentUid": "firebase-plain-uid", "subject": "رياضيات",
        "exam_title": "فرض 2", "score": 12,
        "correction_file_id": "7", "correction_title": "corr.pdf",
    })
    assert r.status_code == 201, r.text
    assert r.json()["correction_file_id"] == "7"
    assert r.json()["correction_title"] == "corr.pdf"
    profile = db.query(Student).filter_by(user_id=plain.id).first()
    assert profile is not None
    assert r.json()["student_id"] == profile.id
    # A second grade reuses the profile (no duplicates).
    r = client.post("/api/v1/grades", json=_flutter_grade_body(plain.id))
    assert r.status_code == 201, r.text
    assert r.json()["student_id"] == profile.id
    assert db.query(Student).filter_by(user_id=plain.id).count() == 1


def test_flutter_grade_old_body_is_422(client, db, seed):
    """The pre-fix Flutter body: camelCase examTitle (no alias),
    correctionBotFileId (int, not a field) and no student id at all
    in the uid form — the backend must reject it, not silently
    create a grade with a missing exam title."""
    auth_as(client, seed["teacher"], ["teacher"])
    r = client.post("/api/v1/grades", json={
        "studentUid": "firebase-student-uid", "studentName": "تلميذ",
        "subject": "رياضيات", "stream": "علوم تجريبية",
        "examTitle": "فرض 1", "score": 15,
        "correctionBotFileId": 7, "correctionFileName": "c.pdf",
    })
    assert r.status_code == 422, r.text
    r = client.post("/api/v1/grades", json={"subject": "رياضيات", "exam_title": "x", "score": 1})
    assert r.status_code == 422, r.text


def test_flutter_announcement_body_by_stream_name(client, db, seed):
    auth_as(client, seed["teacher"], ["teacher"])
    # The Flutter body: target/stream are stream NAMES, not ids.
    r = client.post("/api/v1/announcements", json={
        "title": "إعلان", "body": "نص",
        "target": "علوم تجريبية", "stream": "علوم تجريبية",
    })
    assert r.status_code == 201, r.text
    assert r.json()["target_type"] == "stream"
    assert r.json()["target_ids"] == [seed["stream"].id]
    r = client.post("/api/v1/announcements", json={
        "title": "عام", "body": "نص", "target": "all", "stream": None,
    })
    assert r.status_code == 201, r.text
    assert r.json()["target_type"] == "all"
    assert r.json()["target_ids"] == []
    # Unknown stream name fails loudly, never silently broadcasts.
    r = client.post("/api/v1/announcements", json={
        "title": "x", "body": "y", "target": "شعبة وهمية",
    })
    assert r.status_code == 404, r.text
    # The canonical target_type/target_ids shape still works.
    r = client.post("/api/v1/announcements", json={
        "title": "t", "body": "b", "target_type": "all", "target_ids": [],
    })
    assert r.status_code == 201, r.text


def test_flutter_teacher_add_body_needs_sync(client, db, seed):
    """The pre-fix addTeacher body (name/subject/stream/telegramId)
    is a 422 on POST /teachers (user_id is required there) and a
    200 on POST /teachers/sync — the app must use sync."""
    auth_as(client, seed["admin"], ["admin"])
    old_body = {"name": "أستاذ جديد", "subject": "فيزياء",
                "stream": "علوم تجريبية", "firebaseUid": None,
                "telegramId": 777002}
    r = client.post("/api/v1/teachers", json=old_body)
    assert r.status_code == 422, r.text
    new_body = {k: v for k, v in old_body.items() if k != "firebaseUid"}
    r = client.post("/api/v1/teachers/sync", json=new_body)
    assert r.status_code == 200, r.text
    assert r.json()["subject"] == "فيزياء"


def test_flutter_file_register_body(client, db, seed):
    """The pre-fix uploadViaBot body (category '', no file_id, bot
    fields the schema never had) is a 422; the fixed body registers."""
    auth_as(client, seed["teacher"], ["teacher"])
    r = client.post("/api/v1/files", json={
        "title": "ملخص", "subject": "رياضيات", "category": "",
        "uploaderName": "الأدمن", "uploaderUid": "uid-admin",
        "source": "bot", "botFileId": 7, "storagePath": None,
        "downloadUrl": None, "fileName": "notes.pdf",
    })
    assert r.status_code == 422, r.text
    r = client.post("/api/v1/files", json={
        "title": "ملخص", "subject": "رياضيات", "category": "shared",
        "file_id": "7", "storage_msg_id": 7, "file_name": "notes.pdf",
    })
    assert r.status_code == 201, r.text
    assert r.json()["file_id"] == "7"
    assert r.json()["storage_msg_id"] == 7
    events = _outbox(db, "file", "file.created")
    assert events and events[-1].payload.get("botFileId") == "7"


def test_flutter_notification_old_body_is_422_and_canonical_works(client, db, seed):
    """The pre-fix notifyAdmin body (fileId/fileTitle/type/message)
    has no user_id/title, so it is a 422; the canonical
    NotificationCreate body (admin recipient) is a 201."""
    auth_as(client, seed["admin"], ["admin"])
    r = client.post("/api/v1/notifications", json={
        "fileId": "doc-123", "fileTitle": "درس الرياضيات",
        "type": "request", "message": "أريد هذا الملف.",
    })
    assert r.status_code == 422, r.text
    r = client.post("/api/v1/notifications", json={
        "user_id": seed["admin"].id, "title": "درس الرياضيات",
        "body": "أريد هذا الملف.", "kind": "request",
        "payload": {"fileId": "doc-123", "fromUid": "uid-student"},
    })
    assert r.status_code == 201, r.text
    assert r.json()["kind"] == "request"
    assert r.json()["payload"]["fileId"] == "doc-123"


# ---------------------------------------------------------------- migration
def test_alembic_migration_0002_applies(tmp_path):
    """0001 + 0002 upgrade cleanly on a fresh SQLite file: app_config
    exists and conversation_participants carries the read columns."""
    db_file = tmp_path / "migrate_test.db"
    backend_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = dict(os.environ)
    env["DATABASE_URL"] = f"sqlite:///{db_file}"
    env["TELEGRAM_BOT_TOKEN"] = "test-bot-token"
    env["SECRET_KEY"] = "test-secret"
    proc = subprocess.run(
        [sys.executable, "-m", "alembic", "upgrade", "head"],
        cwd=backend_dir, env=env, capture_output=True, text=True, timeout=120,
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    conn = sqlite3.connect(db_file)
    tables = {row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    assert "app_config" in tables
    assert "users" in tables and "outbox_events" in tables
    cols = {row[1] for row in conn.execute("PRAGMA table_info(conversation_participants)")}
    assert "last_read_message_id" in cols and "last_read_at" in cols
    conn.close()


# ---------------------------------------------------------------- projection-read-shape fixes
# (coordinator follow-ups: the worker must project what the app reads)
def test_patch_users_me_publishes_changed_fields(client, db, seed):
    """PATCH /users/me must carry the changed profile fields in the
    user.updated outbox event, or the Firestore users doc keeps the
    stale name/stream/subject."""
    student = seed["student"]
    auth_as(client, student, ["student"])
    r = client.patch("/api/v1/users/me", json={"realName": "اسم جديد", "stream": "آداب وفلسفة"})
    assert r.status_code == 200, r.text
    events = _outbox(db, "user", "user.updated")
    assert events, "no user.updated event"
    assert events[-1].payload.get("real_name") == "اسم جديد"
    assert events[-1].payload.get("stream") == "آداب وفلسفة"


def test_grade_auto_profile_publishes_student_created(client, db, seed):
    """POST /grades for a user with no Student row auto-creates the
    profile — and must publish student.created so the `students`
    Firestore collection does not silently miss it."""
    fresh = make_user(db, role="student", email="fresh@c.local", real_name="جديد")
    db.add(UserIdentity(user_id=fresh.id, provider="firebase", provider_user_id="firebase-fresh-uid"))
    db.commit()
    auth_as(client, seed["teacher"], ["teacher"])
    r = client.post("/api/v1/grades", json={"studentUid": "firebase-fresh-uid", "subject": "رياضيات",
                                            "exam_title": "فرض", "score": 10, "max_score": 20})
    assert r.status_code == 201, r.text
    events = _outbox(db, "student", "student.created")
    assert len(events) == 1
    assert events[0].payload["user_id"] == fresh.id


def test_mark_notification_read_publishes_event(client, db, seed):
    """Marking a notification read must publish notification.updated —
    the admin screen reads the Firestore fileNotifications doc, so
    without the event the unread count never clears. The created event
    must also carry the client's JSON payload (fileId/fromUid)."""
    admin, target = seed["admin"], seed["student"]
    auth_as(client, admin, ["admin"])
    r = client.post("/api/v1/notifications", json={
        "user_id": target.id, "title": "ملف جديد", "body": "راجع الملف",
        "kind": "file", "payload": {"fileId": "7", "fromUid": "firebase-student-uid"},
    })
    assert r.status_code == 201, r.text
    nid = r.json()["id"]
    created = _outbox(db, "notification", "notification.created")
    assert len(created) == 1
    assert created[0].payload.get("payload") == {"fileId": "7", "fromUid": "firebase-student-uid"}
    auth_as(client, target, ["student"])
    r = client.post(f"/api/v1/notifications/{nid}/read", json={})
    assert r.status_code == 200, r.text
    updated = _outbox(db, "notification", "notification.updated")
    assert len(updated) == 1 and updated[0].payload.get("read") is True


def test_mark_all_read_publishes_events(client, db, seed):
    student = seed["student"]
    for i in range(2):
        db.add(Notification(user_id=student.id, title=f"n{i}", kind="file"))
    db.commit()
    auth_as(client, student, ["student"])
    r = client.post("/api/v1/notifications/read-all", json={})
    assert r.status_code == 200 and r.json()["updated"] == 2
    updated = _outbox(db, "notification", "notification.updated")
    assert len(updated) == 2
    assert {e.payload.get("read") for e in updated} == {True}


# ---------------------------------------------------------------- service-principal teacher assertion
# (coordinator follow-up: the bot mirror can no longer send teacher_id,
# so the service principal may assert teacher_telegram_id instead)
def test_grade_service_principal_may_assert_teacher(client, db, seed, service_token):
    from app.models import Grade, Teacher

    teacher_user = seed["teacher"]
    teacher_profile = db.query(Teacher).filter_by(user_id=teacher_user.id).first()
    db.add(UserIdentity(user_id=teacher_user.id, provider="telegram", provider_user_id="777001"))
    db.commit()
    headers = svc_headers(SERVICE_TOKEN)
    # Asserted teacher resolves to the Teacher row.
    r = client.post("/api/v1/grades", json={
        "student_id": seed["student_profile"].id, "subject": "رياضيات",
        "exam_title": "فرض", "score": 12, "max_score": 20, "teacher_telegram_id": 777001,
    }, headers=headers)
    assert r.status_code == 201, r.text
    grade = db.query(Grade).filter_by(id=r.json()["id"]).first()
    assert grade.teacher_id == teacher_profile.id
    # Unknown Telegram id: falls back to the derived teacher (None for
    # the service principal) instead of failing the mirror.
    r = client.post("/api/v1/grades", json={
        "student_id": seed["student_profile"].id, "subject": "رياضيات",
        "exam_title": "فرض 2", "score": 10, "max_score": 20, "teacher_telegram_id": 999999,
    }, headers=headers)
    assert r.status_code == 201, r.text
    grade2 = db.query(Grade).filter_by(id=r.json()["id"]).first()
    assert grade2.teacher_id is None


def test_grade_human_teacher_cannot_assert_another_teacher(client, db, seed):
    from app.models import Grade, Teacher

    other = make_user(db, role="teacher", email="other-t@c.local", real_name="آخر")
    other_profile = make_teacher(db, other, subject="فيزياء")
    db.add(UserIdentity(user_id=other.id, provider="telegram", provider_user_id="777002"))
    db.commit()
    auth_as(client, seed["teacher"], ["teacher"])
    r = client.post("/api/v1/grades", json={
        "student_id": seed["student_profile"].id, "subject": "رياضيات",
        "exam_title": "فرض", "score": 12, "max_score": 20, "teacher_telegram_id": 777002,
    })
    assert r.status_code == 201, r.text
    grade = db.query(Grade).filter_by(id=r.json()["id"]).first()
    # The caller's own Teacher row wins; the asserted id is ignored.
    assert grade.teacher_id != other_profile.id


def test_announcement_service_principal_may_assert_teacher(client, db, seed, service_token):
    from app.models import Announcement, Teacher

    teacher_user = seed["teacher"]
    db.add(UserIdentity(user_id=teacher_user.id, provider="telegram", provider_user_id="777001"))
    db.commit()
    r = client.post("/api/v1/announcements", json={
        "title": "إعلان", "body": "نص", "target_type": "all", "teacher_telegram_id": 777001,
    }, headers=svc_headers(SERVICE_TOKEN))
    assert r.status_code == 201, r.text
    ann = db.query(Announcement).filter_by(id=r.json()["id"]).first()
    teacher = db.query(Teacher).filter_by(user_id=teacher_user.id).first()
    assert ann.teacher_id == teacher.id


def test_create_student_duplicate_returns_409(client, db, seed):
    """One Student profile per user: a second create is a 409, not a
    500 unique-violation (the bot client re-lists on 409)."""
    auth_as(client, seed["admin"], ["admin"])
    body = {"user_id": seed["student"].id, "stream": "علوم تجريبية"}
    r = client.post("/api/v1/students", json=body)
    assert r.status_code == 409, r.text
    assert "already exists" in r.text
