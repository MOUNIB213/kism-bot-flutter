#!/usr/bin/env python3
"""Backend client for kism.bot — Phase 8 (ecosystem-v4).

Small aiohttp client that mirrors the bot's core SQLite writes to the
central backend (``$BACKEND_URL``, REST ``/api/v1/...``) when one is
configured, and degrades cleanly when it is not.

Design contract (see the module docstring of ``kism.bot`` and the
coordinator's Phase 8 brief):

* ``BACKEND_URL`` empty/absent  -> backend disabled; the bot keeps its
  current direct-SQLite behaviour with zero extra network traffic.
* Backend reachable           -> every core write is mirrored to the
  backend (write-through) with an ``Idempotency-Key`` header so a
  retried write is never applied twice.
* Backend unreachable         -> the local SQLite write still happens
  (the bot never loses data), a warning is logged, and the write is
  queued in memory for retry by :class:`BackendWriteQueue`.
* The queue is IN-MEMORY ONLY. Render free has no persistent disk and
  the bot's SQLite is lost on redeploy, so queued writes do NOT survive
  a restart — this is logged loudly and documented, not hidden.

* ID MAPPING (ecosystem-v4 gap fix): the bot's SQLite keys users by
  telegram_id, but Postgres foreign keys point at Postgres ids
  (users.id / students.id / teachers.id). A Telegram id must NEVER be
  sent where the backend expects a Postgres id — resolve it first with
  ``resolve_user_id`` / ``resolve_student_id`` / ``resolve_teacher_id``
  (lookup-or-create over the backend's own endpoints) and send the
  Postgres id. When resolution fails, skip the mirror; never fall back
  to the Telegram id.

Authentication: when ``BACKEND_SERVICE_TOKEN`` is set it is sent as
``Authorization: Bearer <token>`` (bot service token). When it is not
set, no auth header is sent — the backend is expected to accept the
bot's writes either anonymously from this trusted service or via a
Firebase ID token supplied per-request by the caller (not implemented
here; the bot has no Firebase user identity of its own).

Nothing in this module talks to Telegram and nothing here imports
``kism.bot`` (no import cycle); ``kism.bot`` imports this module.
"""

import asyncio
import logging
import os
import uuid
from datetime import datetime, timezone
from typing import Any, Optional

import aiohttp

logger = logging.getLogger("kism.bot.backend")

# Env knobs (all optional; unset == backend disabled, bot unchanged).
BACKEND_URL = os.getenv("BACKEND_URL", "").strip().rstrip("/")
BACKEND_SERVICE_TOKEN = os.getenv("BACKEND_SERVICE_TOKEN", "").strip()
BACKEND_TIMEOUT = float(os.getenv("BACKEND_TIMEOUT", "5") or 5)
BACKEND_MAX_RETRIES = int(os.getenv("BACKEND_MAX_RETRIES", "3") or 3)
BACKEND_RETRY_BASE_DELAY = float(os.getenv("BACKEND_RETRY_BASE_DELAY", "0.5") or 0.5)


class BackendUnavailable(Exception):
    """Raised when the backend cannot be reached after all retries."""


class BackendError(Exception):
    """Raised when the backend answers with a non-2xx status."""

    def __init__(self, status: int, body: str = "") -> None:
        super().__init__(f"backend returned HTTP {status}: {body[:200]}")
        self.status = status
        self.body = body


def new_idempotency_key() -> str:
    """One fresh key per logical write; reused verbatim on every retry
    of that same write so the backend can deduplicate it."""
    return str(uuid.uuid4())


class BackendClient:
    """Minimal async client for the central backend's ``/api/v1`` REST API.

    The session is created lazily on first use so importing this module
    (and starting the bot with no backend configured) never opens a
    connection. Pass a ``session`` explicitly in tests to inject a fake.
    """

    def __init__(
        self,
        base_url: str = "",
        service_token: str = "",
        timeout: float = BACKEND_TIMEOUT,
        max_retries: int = BACKEND_MAX_RETRIES,
        retry_base_delay: float = BACKEND_RETRY_BASE_DELAY,
        session: Optional[aiohttp.ClientSession] = None,
    ) -> None:
        self._base_url = (base_url or "").strip().rstrip("/")
        self._service_token = service_token or ""
        self._timeout = timeout
        self._max_retries = max(1, max_retries)
        self._retry_base_delay = retry_base_delay
        self._session = session  # injected (tests) or lazily created
        self._owns_session = session is None
        # Cache of resolved Telegram id -> Postgres id mappings
        # ("user:<tg>" / "student:<tg>" / "teacher:<tg>"). A resolved
        # mapping never changes for a given Telegram id, so one lookup
        # per process lifetime is enough; the cache is in-memory only.
        self._id_cache: dict[str, int] = {}
        # Last-known backend health, surfaced via /api/health.
        self.last_ok: Optional[str] = None
        self.last_error: Optional[str] = None

    @classmethod
    def from_env(cls) -> "BackendClient":
        return cls(
            base_url=BACKEND_URL,
            service_token=BACKEND_SERVICE_TOKEN,
            timeout=BACKEND_TIMEOUT,
            max_retries=BACKEND_MAX_RETRIES,
            retry_base_delay=BACKEND_RETRY_BASE_DELAY,
        )

    @property
    def enabled(self) -> bool:
        return bool(self._base_url)

    def status(self) -> dict[str, Any]:
        return {
            "enabled": self.enabled,
            "base_url": self._base_url or None,
            "last_ok": self.last_ok,
            "last_error": self.last_error,
        }

    def _headers(self, idempotency_key: Optional[str] = None) -> dict[str, str]:
        headers: dict[str, str] = {"Content-Type": "application/json"}
        if self._service_token:
            headers["Authorization"] = f"Bearer {self._service_token}"
        if idempotency_key:
            headers["Idempotency-Key"] = idempotency_key
        return headers

    async def _get_session(self) -> aiohttp.ClientSession:
        if self._session is None:
            self._session = aiohttp.ClientSession(
                timeout=aiohttp.ClientTimeout(total=self._timeout)
            )
        return self._session

    async def close(self) -> None:
        if self._session is not None and self._owns_session:
            await self._session.close()
            self._session = None

    async def request(
        self,
        method: str,
        path: str,
        *,
        json_body: Optional[dict[str, Any]] = None,
        idempotency_key: Optional[str] = None,
    ) -> dict[str, Any]:
        """One backend call with retries + exponential backoff.

        The same ``idempotency_key`` is sent on every attempt, so a
        retry after a dropped connection cannot double-apply a write.
        Retries happen only on transport errors / timeouts / 5xx;
        a 4xx is returned to the caller immediately as BackendError.
        Raises BackendUnavailable when the backend is disabled or all
        attempts fail.
        """
        if not self.enabled:
            raise BackendUnavailable("backend disabled (BACKEND_URL not set)")
        url = f"{self._base_url}{path}"
        session = await self._get_session()
        last_exc: Optional[Exception] = None
        for attempt in range(1, self._max_retries + 1):
            try:
                async with session.request(
                    method,
                    url,
                    json=json_body,
                    headers=self._headers(idempotency_key),
                ) as resp:
                    body = await resp.text()
                    if 200 <= resp.status < 300:
                        self.last_ok = datetime.now(timezone.utc).isoformat()
                        self.last_error = None
                        try:
                            return await resp.json() if body else {}
                        except Exception:
                            return {"raw": body}
                    if 400 <= resp.status < 500:
                        raise BackendError(resp.status, body)
                    # 5xx: retryable
                    last_exc = BackendError(resp.status, body)
            except (aiohttp.ClientError, asyncio.TimeoutError) as e:
                last_exc = e
            except BackendError as e:
                # 4xx: not retryable; 5xx stored above and retried.
                if 400 <= e.status < 500:
                    raise
                last_exc = e
            if attempt < self._max_retries:
                delay = self._retry_base_delay * (2 ** (attempt - 1))
                logger.warning(
                    "Backend %s %s failed (attempt %d/%d: %s); "
                    "retrying in %.1fs",
                    method, path, attempt, self._max_retries, last_exc, delay,
                )
                await asyncio.sleep(delay)
        self.last_error = str(last_exc)
        raise BackendUnavailable(
            f"backend {method} {path} failed after "
            f"{self._max_retries} attempts: {last_exc}"
        ) from last_exc

    # -- health ---------------------------------------------------------
    async def health(self) -> dict[str, Any]:
        return await self.request("GET", "/api/v1/health")

    # -- typed write helpers (all POST/PUT; all take an idempotency key)
    async def upsert_user(
        self, payload: dict[str, Any], *, idempotency_key: Optional[str] = None
    ) -> dict[str, Any]:
        return await self.request(
            "PUT",
            f"/api/v1/users/{payload['telegram_id']}",
            json_body=payload,
            idempotency_key=idempotency_key or new_idempotency_key(),
        )

    async def create_grade(
        self, payload: dict[str, Any], *, idempotency_key: Optional[str] = None
    ) -> dict[str, Any]:
        return await self.request(
            "POST",
            "/api/v1/grades",
            json_body=payload,
            idempotency_key=idempotency_key or new_idempotency_key(),
        )

    async def create_announcement(
        self, payload: dict[str, Any], *, idempotency_key: Optional[str] = None
    ) -> dict[str, Any]:
        return await self.request(
            "POST",
            "/api/v1/announcements",
            json_body=payload,
            idempotency_key=idempotency_key or new_idempotency_key(),
        )

    async def create_file(
        self, payload: dict[str, Any], *, idempotency_key: Optional[str] = None
    ) -> dict[str, Any]:
        return await self.request(
            "POST",
            "/api/v1/files",
            json_body=payload,
            idempotency_key=idempotency_key or new_idempotency_key(),
        )

    async def update_channel(
        self, key: str, payload: dict[str, Any], *, idempotency_key: Optional[str] = None
    ) -> dict[str, Any]:
        return await self.request(
            "PUT",
            f"/api/v1/channels/{key}",
            json_body=payload,
            idempotency_key=idempotency_key or new_idempotency_key(),
        )

    # -- Telegram id -> Postgres id resolution (gap fix, ecosystem-v4)
    #
    # The bot's SQLite keys its users by telegram_id and stores that
    # same number in files.uploader_id / grades.student_id,teacher_id /
    # announcements.teacher_id,target_ids. In Postgres those columns
    # are FOREIGN KEYS to Postgres ids (users.id / students.id /
    # teachers.id), so a Telegram id sent as-is is a meaningless FK
    # (and an IntegrityError on insert). Nothing in this client may
    # send a Telegram id where the backend expects a Postgres id:
    # resolve it first with the helpers below. Note the typed write
    # helpers above are pure transport — their payloads MUST already
    # carry Postgres ids; see the resolve helpers and kism.bot.
    async def resolve_user_id(self, telegram_id: int) -> Optional[int]:
        """Lookup-or-create the Postgres users.id for a Telegram id.

        PUT /api/v1/users/{telegram_id} upserts by Telegram identity
        and returns the user row including its Postgres ``id``.
        Returns None only when the backend answered without an id.
        Raises BackendUnavailable / BackendError on transport or HTTP
        failure — the caller must then skip the mirror, never fall
        back to sending the Telegram id.
        """
        cache_key = f"user:{telegram_id}"
        if cache_key in self._id_cache:
            return self._id_cache[cache_key]
        resp = await self.upsert_user({"telegram_id": telegram_id})
        user_id = resp.get("id") if isinstance(resp, dict) else None
        if user_id is None:
            return None
        user_id = int(user_id)
        self._id_cache[cache_key] = user_id
        return user_id

    async def resolve_student_id(
        self, telegram_id: int, *, stream: Optional[str] = None
    ) -> Optional[int]:
        """Lookup-or-create the Postgres students.id for a Telegram id.

        grades.student_id is a FK to students.id (not users.id). There
        is no GET /students/by-telegram endpoint, so this resolves in
        steps over existing endpoints: (1) resolve the Postgres
        users.id via the user upsert, (2) GET /students and match
        user_id; when no profile exists yet, POST /students creates
        one (the service principal is admin). A concurrent create
        surfacing as an error is handled by re-reading the list once
        before giving up.
        """
        cache_key = f"student:{telegram_id}"
        if cache_key in self._id_cache:
            return self._id_cache[cache_key]
        user_id = await self.resolve_user_id(telegram_id)
        if user_id is None:
            return None
        students = await self.request("GET", "/api/v1/students")
        if isinstance(students, list):
            for row in students:
                if isinstance(row, dict) and row.get("user_id") == user_id:
                    student_id = int(row["id"])
                    self._id_cache[cache_key] = student_id
                    return student_id
        try:
            created = await self.request(
                "POST",
                "/api/v1/students",
                json_body={"user_id": user_id, "stream": stream},
                idempotency_key=new_idempotency_key(),
            )
        except (BackendUnavailable, BackendError):
            # Possibly a concurrent create (students.user_id is
            # unique): re-read the list once before giving up.
            students = await self.request("GET", "/api/v1/students")
            if isinstance(students, list):
                for row in students:
                    if isinstance(row, dict) and row.get("user_id") == user_id:
                        student_id = int(row["id"])
                        self._id_cache[cache_key] = student_id
                        return student_id
            raise
        if not isinstance(created, dict) or created.get("id") is None:
            return None
        student_id = int(created["id"])
        self._id_cache[cache_key] = student_id
        return student_id

    async def resolve_teacher_id(
        self, telegram_id: int, *, name: str, subject: str, stream: Optional[str] = None
    ) -> Optional[int]:
        """Lookup-or-create the Postgres teachers.id for a Telegram id.

        POST /teachers/sync upserts by Telegram identity (then name +
        subject) and returns the teacher row including its Postgres
        ``id``. NOTE: no current backend write accepts a teacher id
        from the bot — POST /grades and POST /announcements derive the
        teacher from the caller's identity and ignore any teacher_id
        in the body — so this helper is currently exercised by tests
        and kept ready for when the contract gains a teacher field;
        do not call it just to discard the result.
        """
        cache_key = f"teacher:{telegram_id}"
        if cache_key in self._id_cache:
            return self._id_cache[cache_key]
        resp = await self.request(
            "POST",
            "/api/v1/teachers/sync",
            json_body={
                "name": name,
                "subject": subject,
                "stream": stream,
                "telegram_id": telegram_id,
            },
            idempotency_key=new_idempotency_key(),
        )
        if not isinstance(resp, dict) or resp.get("id") is None:
            return None
        teacher_id = int(resp["id"])
        self._id_cache[cache_key] = teacher_id
        return teacher_id


class BackendWriteQueue:
    """In-memory retry queue for backend writes that failed.

    Items are ``(method, path, payload, idempotency_key)`` tuples.
    :meth:`run` drains the queue forever, retrying each item with the
    SAME idempotency key so a late success cannot double-apply.
    After ``max_attempts`` failed drains an item is dropped — but only
    after a loud error log, because the local SQLite copy of the write
    already exists (the bot never loses data; the backend copy is the
    only thing at risk).

    WARNING: in-memory only — queued writes are LOST on restart
    (Render free has no persistent disk). Logged at enqueue time.
    """

    def __init__(
        self,
        client: BackendClient,
        max_attempts: int = 5,
        retry_delay: float = 10.0,
    ) -> None:
        self._client = client
        self._queue: asyncio.Queue = asyncio.Queue()
        self._max_attempts = max_attempts
        self._retry_delay = retry_delay

    def __len__(self) -> int:
        return self._queue.qsize()

    async def enqueue(
        self,
        method: str,
        path: str,
        payload: dict[str, Any],
        idempotency_key: str,
    ) -> None:
        await self._queue.put(
            {
                "method": method,
                "path": path,
                "payload": payload,
                "idempotency_key": idempotency_key,
                "attempts": 0,
            }
        )
        logger.warning(
            "Backend write queued for retry (in-memory only — LOST on "
            "restart): %s %s idempotency_key=%s queue_depth=%d",
            method, path, idempotency_key, self._queue.qsize(),
        )

    async def drain_once(self) -> int:
        """Try every queued item once; requeue failures. Returns the
        number of items successfully flushed. Used by tests and by
        :meth:`run`."""
        flushed = 0
        pending: list[dict[str, Any]] = []
        while not self._queue.empty():
            pending.append(self._queue.get_nowait())
        for item in pending:
            item["attempts"] += 1
            try:
                await self._client.request(
                    item["method"],
                    item["path"],
                    json_body=item["payload"],
                    idempotency_key=item["idempotency_key"],
                )
                flushed += 1
                logger.info(
                    "Queued backend write flushed: %s %s "
                    "idempotency_key=%s",
                    item["method"], item["path"], item["idempotency_key"],
                )
            except (BackendUnavailable, BackendError) as e:
                if item["attempts"] >= self._max_attempts:
                    logger.error(
                        "Dropping queued backend write after %d attempts "
                        "(local SQLite copy still exists; backend copy "
                        "missing): %s %s idempotency_key=%s error=%s",
                        item["attempts"], item["method"], item["path"],
                        item["idempotency_key"], e,
                    )
                else:
                    await self._queue.put(item)
                    logger.warning(
                        "Queued backend write still failing "
                        "(attempt %d/%d): %s %s: %s",
                        item["attempts"], self._max_attempts,
                        item["method"], item["path"], e,
                    )
            finally:
                self._queue.task_done()
        return flushed

    async def run(self) -> None:
        """Background worker: drain, wait, repeat until cancelled."""
        while True:
            try:
                if len(self) > 0:
                    await self.drain_once()
            except asyncio.CancelledError:
                raise
            except Exception as e:  # never let the worker die silently
                logger.exception("Backend retry worker error: %s", e)
            await asyncio.sleep(self._retry_delay)
