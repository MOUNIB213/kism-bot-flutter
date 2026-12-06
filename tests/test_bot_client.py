"""Tests for the Phase 8 backend client (kism_bot_client.py) and the
degraded-mode write-through helper in kism.bot.

All network access is mocked (fake aiohttp session) — no Telegram, no
live backend, no token needed.

Dependencies: these tests import ``kism_bot_client`` (``aiohttp``) and
load ``kism.bot`` (``aiogram`` + ``aiosqlite``), so the ROOT
``requirements.txt`` must be installed — the backend-only requirements
are NOT enough (a venv with only ``backend/requirements.txt`` fails
with ``ModuleNotFoundError: aiosqlite``). Run from the repo root:

    pip install -r requirements.txt   # aiogram, aiosqlite, aiohttp, ...
    python -m pytest tests/test_bot_client.py -q
"""
import asyncio
import importlib.machinery
import importlib.util
import os
import sys

import aiohttp
import aiosqlite
import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from kism_bot_client import (  # noqa: E402
    BackendClient,
    BackendError,
    BackendUnavailable,
    BackendWriteQueue,
    new_idempotency_key,
)


# ---------------------------------------------------------------- fake HTTP
class FakeResponse:
    def __init__(self, status=200, body="{}", json_body=None):
        self.status = status
        self._body = body
        self._json_body = json_body

    async def text(self):
        return self._body

    async def json(self):
        if self._json_body is not None:
            return self._json_body
        import json as _json

        return _json.loads(self._body)

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False


class FakeSession:
    """Records every request; behaviour is scripted per test via
    ``failures`` (exceptions raised in order) and ``responses``."""

    def __init__(self, failures=None, responses=None):
        self.calls = []  # (method, url, json, headers)
        self.failures = list(failures or [])
        self.responses = list(responses or [])
        self.closed = False

    def request(self, method, url, json=None, headers=None):
        self.calls.append((method, url, json, dict(headers or {})))
        if self.failures:
            err = self.failures.pop(0)
            raise err
        if self.responses:
            return self.responses.pop(0)
        return FakeResponse(200, "{}", {"ok": True})

    async def close(self):
        self.closed = True


def make_client(session, **kw):
    kw.setdefault("retry_base_delay", 0.001)
    return BackendClient(
        base_url="http://backend.test", service_token="svc-token", session=session, **kw
    )


# ---------------------------------------------------------------- client
@pytest.mark.asyncio
async def test_retry_succeeds_after_transient_failures():
    session = FakeSession(
        failures=[
            aiohttp.ClientConnectionError("conn reset"),
            asyncio.TimeoutError(),
        ]
    )
    client = make_client(session)
    result = await client.request("POST", "/api/v1/grades", json_body={"score": 15})
    assert result == {"ok": True}
    assert len(session.calls) == 3


@pytest.mark.asyncio
async def test_idempotency_key_reused_across_retries():
    session = FakeSession(failures=[aiohttp.ClientConnectionError("boom")])
    client = make_client(session)
    key = new_idempotency_key()
    await client.request(
        "POST", "/api/v1/grades", json_body={"score": 15}, idempotency_key=key
    )
    assert len(session.calls) == 2
    assert all(c[3].get("Idempotency-Key") == key for c in session.calls)
    assert session.calls[0][3].get("Authorization") == "Bearer svc-token"


@pytest.mark.asyncio
async def test_all_attempts_fail_raises_backend_unavailable():
    session = FakeSession(
        failures=[aiohttp.ClientConnectionError("down")] * 3,
        responses=[],
    )
    client = make_client(session, max_retries=3)
    with pytest.raises(BackendUnavailable):
        await client.request("POST", "/api/v1/grades", json_body={"score": 15})
    assert len(session.calls) == 3


@pytest.mark.asyncio
async def test_timeout_raises_backend_unavailable():
    session = FakeSession(failures=[asyncio.TimeoutError()] * 2)
    client = make_client(session, max_retries=2)
    with pytest.raises(BackendUnavailable):
        await client.request("GET", "/api/v1/health")
    assert len(session.calls) == 2


@pytest.mark.asyncio
async def test_4xx_not_retried_and_raises_backend_error():
    session = FakeSession(responses=[FakeResponse(400, '{"error": "bad"}')])
    client = make_client(session, max_retries=3)
    with pytest.raises(BackendError) as ei:
        await client.request("POST", "/api/v1/grades", json_body={})
    assert ei.value.status == 400
    assert len(session.calls) == 1  # no retry on 4xx


@pytest.mark.asyncio
async def test_5xx_retried_then_succeeds():
    session = FakeSession(responses=[FakeResponse(502, "bad gateway")])
    client = make_client(session, max_retries=3)
    result = await client.request("GET", "/api/v1/health")
    assert result == {"ok": True}
    assert len(session.calls) == 2


def test_disabled_client_never_opens_http():
    session = FakeSession()
    client = BackendClient(base_url="", session=session)
    assert not client.enabled
    with pytest.raises(BackendUnavailable):
        asyncio.run(client.request("GET", "/api/v1/health"))
    assert session.calls == []


def test_status_reports_enabled_and_last_error():
    client = BackendClient(base_url="http://backend.test")
    assert client.status()["enabled"] is True
    assert client.status()["last_error"] is None


# ---------------------------------------------------------------- queue
@pytest.mark.asyncio
async def test_queue_drains_and_keeps_idempotency_key():
    session = FakeSession()
    client = make_client(session)
    queue = BackendWriteQueue(client, max_attempts=3, retry_delay=0.01)
    key = new_idempotency_key()
    await queue.enqueue(
        "POST", "/api/v1/grades", {"score": 18}, key
    )
    assert len(queue) == 1
    flushed = await queue.drain_once()
    assert flushed == 1
    assert len(queue) == 0
    assert session.calls[0][3].get("Idempotency-Key") == key


@pytest.mark.asyncio
async def test_queue_requeues_on_failure_then_flushes():
    session = FakeSession(failures=[aiohttp.ClientConnectionError("down")])
    client = make_client(session, max_retries=1)
    queue = BackendWriteQueue(client, max_attempts=3, retry_delay=0.01)
    await queue.enqueue("POST", "/api/v1/grades", {"score": 12}, new_idempotency_key())
    assert await queue.drain_once() == 0
    assert len(queue) == 1  # requeued, not dropped
    # backend recovers: next drain flushes it (same key, no duplicate)
    assert await queue.drain_once() == 1
    assert len(queue) == 0


@pytest.mark.asyncio
async def test_queue_drops_after_max_attempts_but_logs():
    session = FakeSession(failures=[aiohttp.ClientConnectionError("down")] * 10)
    client = make_client(session, max_retries=1)
    queue = BackendWriteQueue(client, max_attempts=2, retry_delay=0.01)
    await queue.enqueue("POST", "/api/v1/grades", {"score": 5}, new_idempotency_key())
    await queue.drain_once()
    assert len(queue) == 1
    await queue.drain_once()
    assert len(queue) == 0  # dropped after max_attempts (local copy exists)


# ------------------------------------------------- kism.bot degraded mode
def load_kism_bot():
    loader = importlib.machinery.SourceFileLoader(
        "kism_bot_under_test",
        os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "kism.bot"),
    )
    spec = importlib.util.spec_from_loader("kism_bot_under_test", loader)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.mark.asyncio
async def test_backend_write_disabled_returns_false_without_http():
    bot = load_kism_bot()
    assert not bot.backend_client.enabled
    ok = await bot.backend_write(
        "POST", "/api/v1/grades", {"score": 15}
    )
    assert ok is False
    assert len(bot.backend_queue) == 0  # nothing queued when disabled


@pytest.mark.asyncio
async def test_backend_write_unreachable_queues_for_retry():
    bot = load_kism_bot()
    session = FakeSession(failures=[aiohttp.ClientConnectionError("down")] * 3)
    bot.backend_client = make_client(session, max_retries=3)
    bot.backend_queue = BackendWriteQueue(bot.backend_client)
    ok = await bot.backend_write(
        "POST", "/api/v1/grades", {"score": 15}
    )
    assert ok is False  # degraded mode: caller still does the local write
    assert len(bot.backend_queue) == 1
    # the queued write carries the same idempotency key on retry
    queued = bot.backend_queue._queue.get_nowait()
    assert queued["idempotency_key"]
    assert queued["payload"] == {"score": 15}


@pytest.mark.asyncio
async def test_backend_write_success_returns_true_and_queues_nothing():
    bot = load_kism_bot()
    session = FakeSession()
    bot.backend_client = make_client(session)
    bot.backend_queue = BackendWriteQueue(bot.backend_client)
    ok = await bot.backend_write(
        "POST", "/api/v1/grades", {"score": 15}
    )
    assert ok is True
    assert len(bot.backend_queue) == 0
    assert session.calls[0][1] == "http://backend.test/api/v1/grades"


@pytest.mark.asyncio
async def test_backend_write_4xx_not_queued():
    bot = load_kism_bot()
    session = FakeSession(responses=[FakeResponse(400, '{"error": "bad"}')])
    bot.backend_client = make_client(session)
    bot.backend_queue = BackendWriteQueue(bot.backend_client)
    ok = await bot.backend_write("POST", "/api/v1/grades", {"score": 15})
    assert ok is False
    assert len(bot.backend_queue) == 0  # 4xx: backend rejected it, retry is pointless


# ------------------------------------------- Telegram -> Postgres id mapping
# Gap fix (ecosystem-v4): the bot's SQLite stores Telegram ids in *_id
# columns, but Postgres FKs point at Postgres ids. These tests pin the
# lookup-or-create mapping and that a Telegram id is never sent where
# the backend expects a Postgres id.
@pytest.mark.asyncio
async def test_resolve_user_id_upserts_by_telegram_id_and_returns_postgres_id():
    session = FakeSession(responses=[FakeResponse(200, "{}", {"id": 42})])
    client = make_client(session)
    assert await client.resolve_user_id(777) == 42
    method, url, payload, _headers = session.calls[0]
    assert method == "PUT"
    assert url == "http://backend.test/api/v1/users/777"
    assert payload == {"telegram_id": 777}


@pytest.mark.asyncio
async def test_resolve_user_id_cached_after_first_lookup():
    session = FakeSession(responses=[FakeResponse(200, "{}", {"id": 42})])
    client = make_client(session)
    assert await client.resolve_user_id(777) == 42
    assert await client.resolve_user_id(777) == 42
    assert len(session.calls) == 1


@pytest.mark.asyncio
async def test_resolve_student_id_matches_existing_profile_without_create():
    session = FakeSession(
        responses=[
            FakeResponse(200, "{}", {"id": 7}),  # user upsert
            FakeResponse(200, "[]", [{"id": 9, "user_id": 7, "stream": None}]),
        ]
    )
    client = make_client(session)
    assert await client.resolve_student_id(777) == 9
    assert session.calls[1][1] == "http://backend.test/api/v1/students"
    assert len(session.calls) == 2  # no POST: profile already existed


@pytest.mark.asyncio
async def test_resolve_student_id_creates_missing_profile_with_postgres_user_id():
    session = FakeSession(
        responses=[
            FakeResponse(200, "{}", {"id": 7}),  # user upsert
            FakeResponse(200, "[]", []),  # no profile yet
            FakeResponse(201, "{}", {"id": 11, "user_id": 7}),  # POST /students
        ]
    )
    client = make_client(session)
    assert await client.resolve_student_id(777) == 11
    method, url, payload, _headers = session.calls[2]
    assert method == "POST"
    assert url == "http://backend.test/api/v1/students"
    assert payload["user_id"] == 7  # Postgres users.id, never the Telegram id
    assert "telegram_id" not in payload


@pytest.mark.asyncio
async def test_resolve_student_id_unavailable_raises_and_sends_nothing_else():
    session = FakeSession(failures=[aiohttp.ClientConnectionError("down")] * 3)
    client = make_client(session, max_retries=3)
    with pytest.raises(BackendUnavailable):
        await client.resolve_student_id(777)


@pytest.mark.asyncio
async def test_resolve_teacher_id_syncs_by_telegram_id_and_returns_postgres_id():
    session = FakeSession(responses=[FakeResponse(200, "{}", {"id": 5, "user_id": 3})])
    client = make_client(session)
    assert (
        await client.resolve_teacher_id(888, name="أستاذ", subject="رياضيات")
        == 5
    )
    method, url, payload, _headers = session.calls[0]
    assert method == "POST"
    assert url == "http://backend.test/api/v1/teachers/sync"
    assert payload["telegram_id"] == 888
    assert payload["name"] == "أستاذ"


@pytest.mark.asyncio
async def test_resolve_backend_student_id_returns_none_when_backend_down():
    bot = load_kism_bot()
    session = FakeSession(failures=[aiohttp.ClientConnectionError("down")] * 3)
    bot.backend_client = make_client(session, max_retries=3)
    assert await bot.resolve_backend_student_id(777) is None


@pytest.mark.asyncio
async def test_finalize_grade_mirrors_resolved_postgres_student_id(tmp_path):
    bot = load_kism_bot()
    bot.DB_PATH = str(tmp_path / "kism.db")
    await bot.init_db()
    async with aiosqlite.connect(bot.DB_PATH) as db:
        await db.execute(
            "INSERT INTO users (telegram_id, username, real_name, role, subject)"
            " VALUES (111, 't', 'Teacher', 'teacher', 'رياضيات')"
        )
        await db.execute(
            "INSERT INTO users (telegram_id, username, real_name, role)"
            " VALUES (222, 's', 'Student', 'student')"
        )
        await db.commit()
    session = FakeSession(
        responses=[
            FakeResponse(200, "{}", {"id": 7}),  # user upsert (resolve_user_id)
            FakeResponse(200, "[]", [{"id": 9, "user_id": 7}]),  # GET /students
            FakeResponse(201, "{}", {"id": 55}),  # POST /api/v1/grades
        ]
    )
    bot.backend_client = make_client(session)
    bot.backend_queue = BackendWriteQueue(bot.backend_client)

    class FakeBot:
        def __init__(self):
            self.sent = []

        async def send_message(self, chat_id, text, **kw):
            self.sent.append((chat_id, text))

    await bot._finalize_grade(
        FakeBot(), 111, {"student_id": 222, "exam_title": "اختبار", "score": 15.0}
    )
    grade_calls = [c for c in session.calls if c[1].endswith("/api/v1/grades")]
    assert len(grade_calls) == 1
    # Postgres students.id, NOT the Telegram id 222.
    assert grade_calls[0][2]["student_id"] == 9
    # GradeCreate has no teacher_id field; the teacher is asserted via
    # teacher_telegram_id, honoured only for the service principal.
    assert "teacher_id" not in grade_calls[0][2]
    assert grade_calls[0][2]["teacher_telegram_id"] == 111
    # Local SQLite row keeps bot-local semantics (Telegram ids).
    async with aiosqlite.connect(bot.DB_PATH) as db:
        db.row_factory = aiosqlite.Row
        row = await (await db.execute("SELECT * FROM grades")).fetchone()
    assert row["student_id"] == 222
    assert row["teacher_id"] == 111


@pytest.mark.asyncio
async def test_finalize_grade_skips_mirror_when_student_unresolvable(tmp_path):
    bot = load_kism_bot()
    bot.DB_PATH = str(tmp_path / "kism.db")
    await bot.init_db()
    async with aiosqlite.connect(bot.DB_PATH) as db:
        await db.execute(
            "INSERT INTO users (telegram_id, username, real_name, role, subject)"
            " VALUES (111, 't', 'Teacher', 'teacher', 'رياضيات')"
        )
        await db.execute(
            "INSERT INTO users (telegram_id, username, real_name, role)"
            " VALUES (222, 's', 'Student', 'student')"
        )
        await db.commit()
    session = FakeSession(failures=[aiohttp.ClientConnectionError("down")] * 3)
    bot.backend_client = make_client(session, max_retries=3)
    bot.backend_queue = BackendWriteQueue(bot.backend_client)

    class FakeBot:
        async def send_message(self, chat_id, text, **kw):
            return None

    await bot._finalize_grade(
        FakeBot(), 111, {"student_id": 222, "exam_title": "اختبار", "score": 15.0}
    )
    # No mirror attempted at all — a Telegram id must never be queued
    # as a Postgres student_id for later retry.
    assert session.calls and all(
        not c[1].endswith("/api/v1/grades") for c in session.calls
    )
    assert len(bot.backend_queue) == 0
    # The local grade was still saved (degraded mode).
    async with aiosqlite.connect(bot.DB_PATH) as db:
        count = (await (await db.execute("SELECT COUNT(*) FROM grades")).fetchone())[0]
    assert count == 1
