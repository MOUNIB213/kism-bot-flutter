# SYSTEM_ARCHITECTURE.md — 3AM3 / KISM Ecosystem v4

> Status: **v4 design document.** The v3.1.0 system (single-file bot +
> SQLite + Firestore read-model) is verified in-tree at commit `2cfe4a8`.
> The v4 components — `backend/` (FastAPI + PostgreSQL + Alembic + outbox
> sync worker), the refactored `kism.bot`, the rewired Flutter app
> (Firestore read-only), and the rewritten Firestore rules — are being
> built on sibling tracks in parallel with this document. Where this doc
> describes v4 behaviour, it describes the **planned** contract those
> tracks implement; anything marked **(v4, planned)** was not verified
> live here (no Postgres, no Render, no Firebase emulator in this
> worktree). See the Phase 16 checklist in `DEPLOYMENT_GUIDE.md` for
> what is verified vs. unverified.

## 1. What changed in v4 (one paragraph)

v3.1 had two sources of truth that could drift: the bot's local SQLite
(`kism_local.db`) and Firestore, which the Flutter app both read *and*
wrote directly. v4 collapses that to **one system of record — PostgreSQL,
owned exclusively by a FastAPI backend** — and turns everything else into
a client of it: the Telegram bot calls the backend API instead of owning
the database, the Flutter app reads Firestore only (never writes domain
data directly), and a sync worker mirrors approved Postgres rows into
Firestore through a transactional outbox, so the read-model can lag but
can never silently diverge. Firebase Auth remains the identity provider;
Telegram remains a login/verification channel, not a database.

## 2. Data-flow diagram

```
                          Firebase Auth
                     (identity provider: email /
                      Google / anonymous / Telegram-linked)
                                │
              ┌─────────────────┼─────────────────┐
              ▼                 ▼                 ▼
      Flutter app        FastAPI backend     Telegram bot
      (kism_app/)        (backend/)          (kism.bot)
   Firestore read-only   system of record    client of backend
   + Firebase ID token   verifies ID tokens  BOT_TOKEN + ADMIN_IDS
   for every API call    enforces RBAC        BACKEND_URL → backend
              │                 │                 │
              │  REST /api/*    │                 │ REST /api/*
              │  (Bearer token) ▼                 │
              │          PostgreSQL               │
              │          (Render managed)         │
              │          users, files, grades,    │
              │          announcements, chats,    │
              │          outbox (transactional)   │
              │                 │                 │
              │                 ▼                 │
              │          Sync worker              │
              │          (backend/ worker)        │
              │          outbox → Firestore       │
              │                 │                 │
              └────────► Firestore ◄──────────────┘
                         read-model only
                    (rules: default-deny,
                     client writes removed)
```

Key invariants:

1. **All writes go through the backend.** No client (Flutter, bot)
   writes domain data to Firestore or Postgres directly.
2. **Reads are split by freshness need.** The Flutter app reads the
   Firestore read-model for lists/feeds (fast, offline-capable);
   authoritative reads (my profile/role, my grades, admin views) go to
   the backend, which reads Postgres.
3. **The outbox is transactional.** A domain write and its outbox row
   commit in the same Postgres transaction — either both happen or
   neither. The sync worker then delivers outbox rows to Firestore
   at-least-once (see §6 for duplicates/failure modes).
4. **Auth is verified server-side, everywhere.** The backend verifies
   Firebase ID tokens with the Admin SDK (service account); the bot
   verifies them the same way when its service account is configured
   (v3.1 behaviour, kept in v4). A token the server cannot verify is
   treated as anonymous/unauthenticated — never as a role.

## 3. Component table

| Component | Path / service | Runtime | Owns | Talks to |
|---|---|---|---|---|
| Telegram bot | `kism.bot` → Render service `kism-bot` | Python 3.12, aiogram 3.25+, aiohttp | Telegram UX, login-approval buttons, file pipe via Telegram storage channel | Backend API (`BACKEND_URL`); Telegram API; Firestore **only** via backend/service-account token verification |
| FastAPI backend | `backend/` → Render service `kism-backend` | Python 3.12, FastAPI, SQLAlchemy, Alembic, uvicorn | All domain writes, RBAC, token verification, outbox writes | Postgres (`DATABASE_URL`); Firebase Admin SDK |
| Sync worker | `backend/` worker → Render service `kism-sync` | Python 3.12 | Outbox → Firestore mirroring | Postgres (outbox table); Firestore via service account |
| PostgreSQL | Render managed `kism-postgres` | Postgres (Render) | System of record | Backend + worker only |
| Firestore | Firebase project `3AM3` / `am3-9b8a6` (eur3) | Firestore | Read-model the Flutter app subscribes to | Sync worker (writes); Flutter app (reads) |
| Flutter app | `kism_app/` → APK `com.threeamthree.app` | Flutter (stable), Dart | UI, auth flows, file upload/download UX | Backend API (writes + authoritative reads); Firestore (read-model); Telegram login via bot |
| CI | `.github/workflows/build-apk.yml` | GitHub Actions | Format/analyze/test gates, APK build + retry, artifact | GitHub Secrets only (signing + Firebase config) |
| Firebase Auth | Firebase console | — | Identity: email, Google, anonymous, Telegram-linked identities | Flutter app; backend/bot (verification) |

## 4. DB schema summary

### 4.1 PostgreSQL — system of record (v4, planned)

Derived from the v3.1 SQLite schema in `kism.bot` (`init_db`) and the
Firestore collections in `kism_app/firebase/firestore.rules`. The
backend track owns the exact Alembic DDL; this table is the contract
this doc and the docs reference. Column names/types below are the
**intended mapping**; confirm against `backend/alembic/versions/*`
before writing SQL by hand.

| Table | Purpose | Key columns (intended) |
|---|---|---|
| `users` | One row per person (Telegram and/or Firebase identity) | `id` (PK), `telegram_id` (unique, nullable), `firebase_uid` (unique, nullable), `username`, `real_name`, `role` (`student`/`teacher`/`admin`), `subject`, `stream`, `status` (`pending`/`ok`/…), `is_banned`, `created_at` |
| `identities` | Telegram ↔ Firebase linkage | `id`, `firebase_uid`, `telegram_id`, `created_at` |
| `streams` | Class streams + their subjects | `id`/`key`, `name`, `subjects` (array/JSON) |
| `files` | Shared class files (metadata; bytes live in the Telegram storage channel) | `id`, `uploader_id` → users, `firebase_uid`, `subject`, `title`, `file_id` (Telegram), `storage_msg_id`, `file_name`, `category`, `created_at` |
| `grades` | Marks | `id`, `student_id` → users, `teacher_id` → users, `subject`, `exam_title`, `score`, `max_score` (default 20.0), `correction_file_id`, `correction_title`, `created_at` |
| `announcements` | Announcements | `id`, `teacher_id` → users, `title`, `body`, `target_type`, `target_ids` (JSON), `created_at` |
| `chats` + `chat_messages` | Teacher chats | `chats.id`, `participant_uids` (array); `chat_messages.id`, `chat_id` → chats, `sender_uid`, `sender_name`, `text`, `read_by` (array), `created_at` |
| `teachers` | Teacher directory | `id`, `name`, `subject`, `stream`, `firebase_uid`, `telegram_id`, `created_at` |
| `file_notifications` | File requests/reports for admins | `id`, `file_id`, `from_uid`, `from_name`, `type` (`request`/`report`), `message`, `read`, `created_at` |
| `auth_sessions` | Telegram login sessions (code + approval token) | `session_id` (PK), `telegram_id`, `code` (6-digit), `status` (`pending`/`approved`/`rejected`), `token`, `created_at` |
| `outbox` | **Transactional outbox** (v4, new) | `id`, `aggregate_type`, `aggregate_id`, `event_type`, `payload` (JSONB), `status` (`pending`/`sent`/`failed`/`dead`), `attempts`, `created_at`, `processed_at` |
| `audit_log` | **Audit log** (v4, new) | `id`, `actor_uid`, `actor_role`, `action`, `target_type`, `target_id`, `details` (JSONB), `created_at` |

Notes:

- `users.role` and `users.status` are **server-owned**: only the backend
  (admin action) changes them. Clients can update their own profile
  fields (`real_name`, `stream`, `subject`) but never `role`/`status` —
  mirroring the v3.1 Firestore rules, now enforced in Postgres + API.
- `auth_sessions.code` is 6 digits, `token` is `secrets.token_urlsafe(32)`
  (v3.1). v4 adds an expiry: sessions older than the configured TTL
  (10 minutes, matching the v3.1 login-code window) must be rejected
  even if still `pending` — see `SECURITY_AUDIT.md` §3 (A-03).
- The outbox is the **only** path from Postgres to Firestore. Nothing
  else writes Firestore.

### 4.2 Firestore — read-model (v4)

Same collections as v3.1 (`users`, `identities`, `streams`, `classFiles`,
`chats/{id}/messages`, `grades`, `announcements`, `teachers`, `config`,
`fileNotifications`), now **written only by the sync worker's service
account** and **read by authenticated clients**. The rewritten rules
(sibling track) must default-deny everything not explicitly allowed and
must not grant client writes to domain collections. The v3.1 rules file
(`kism_app/firebase/firestore.rules` at `2cfe4a8`) is the starting point;
its per-collection read predicates (owner / teacher-of-student / admin /
chat participant) are preserved as *read* predicates only.

**Projection shapes (gap-fix track, 2026-12-06):** the worker projects
what the app actually reads — verbatim snake_case payloads matched no
query, so the worker enriches from Postgres. `grades` docs carry
`studentUid` / `teacherUid` / `studentName` / `teacherName` /
`examTitle` / `score` (camelCase); `chats` docs carry `participantUids`
(Firebase uids resolved from `participant_ids`); notifications project
to `fileNotifications` in the v3.1 shape (`fileId`, `fileTitle`, `type`,
`message`, `read`, `fromUid`, `fromName`) — the app never reads a
`notifications` collection, and read/unread is kept in sync by
`notification.updated` events from mark-read / read-all; `users` docs
carry both `real_name` and `realName`. Outbox idempotency keys are
per-event (a uuid suffix): the old `{type}:{id}:{event}:v{version}`
key swallowed repeated updates of one aggregate. A wrong service token
is rejected with 401 immediately and never falls through to Firebase
verification (which 503s when unconfigured).

### 4.3 What is deliberately NOT stored where

- **File bytes** are not in Postgres or Firestore: they live in the
  private Telegram storage channel (v3.1 design, kept). Postgres/Firestore
  store only metadata + the Telegram `file_id` / `storage_msg_id`.
- **Secrets** are not in git, Postgres, or Firestore: keystore,
  `key.properties`, service-account JSON and `DATABASE_GUIDE.md` live
  only in GitHub Secrets / Render env vars / the operator's machine.
- **SQLite (`kism_local.db`)** is a v3.1 artefact. In v4 it survives only
  as the bot's degraded-mode fallback on a local machine; on Render free
  tier it is **not durable** (no persistent disk) and must never be
  treated as a second source of truth.

## 5. Auth / RBAC summary

| Principal | How they authenticate | What they can do |
|---|---|---|
| Student | Firebase Auth (email / Google / anonymous-then-linked) or Telegram login (6-digit code or in-bot approve button) | Read own profile, own grades, class files, announcements, streams; upload files as self; request/report files; chat as a participant |
| Teacher | Same, with `users.role = 'teacher'` | All student abilities, plus: create grades (as self, `teacherUid == caller`), manage own grades, create announcements, appear in teacher directory, message students |
| Admin | Same, with `users.role = 'admin'` (set only by an existing admin / direct DB action — never self-granted) | All teacher abilities, plus: approve/reject users (`status`, `role`), manage streams, `config/*`, read/update file notifications, ban users, manage channels |
| Telegram bot | `BOT_TOKEN` (Telegram) + `ADMIN_IDS` env (bot-side admin commands) | Bot commands; login approvals; file pipe. Bot-side admin checks use `ADMIN_IDS`, which is **separate** from Firestore/backend `role='admin'` — the two lists must be kept in sync by the operator (see `SECURITY_AUDIT.md` §3, A-06) |
| Telegram bot → backend (server-to-server) | `BACKEND_SERVICE_TOKEN` as `Authorization: Bearer <token>` (env, same value on both services) | Mirror writes only: user upsert by Telegram id, grades, announcements, files, channel upserts. Authenticates as a dedicated service principal with admin scope; **not** a user token and never shipped in the app. Unset token = service auth disabled (fail closed). See §5.1 and `SECURITY_AUDIT.md` §4, R-09 |
| Backend / sync worker | Service-account JSON (Firebase Admin SDK) + `DATABASE_URL` | Verify ID tokens; write Firestore read-model; read/write Postgres |
| Anonymous (unauthenticated) | — | Nothing except `GET /health`, `/api/health`, `/api/v1/health` and starting a login flow. No data reads. |

### 5.1 API contract: `/api/v1` + client mapping (contract fix, 2026-12-05)

The Flutter app (`api_service.dart` `_backendUri`) and the bot client
(`kism_bot_client.py`) call **only** `/api/v1/...`. Every business
router is mounted under `/api/v1`; nothing business is mounted at
root (root keeps only `/health` and `/api/health`, plus
`/api/v1/health` for the app's health probe). This was a real break:
the v4 merge mounted all routers at root, so every client backend
call 404'd, and the backend had no service-token auth path at all, so
bot mirror writes would have failed 401/503. Caught by the integrator
comparing the client call sites against the backend route table, and
fixed by the contract-fix track (see `backend/tests/test_contract.py`,
which enumerates every client-called route and asserts non-404).

Client concepts that do not map 1:1 onto backend models:

| Client call | Backend mapping |
|---|---|
| `POST /streams`, `DELETE /streams/{id}` | `Class` rows (a stream IS a class; `Class.name` is the stream name) |
| `POST/DELETE /streams/{id}/subjects` | `Subject` rows scoped by `stream` (= class stream or name); names are globally unique, so re-adding an existing subject returns it (200) |
| `POST /chats`, `POST /chats/{id}/messages`, `POST /chats/{id}/read` | Same `Conversation`/`Message` tables as `/conversations`, with chat-shaped payloads (`{teacherUid, teacherName}`, `{text}`); teacher resolved by Firebase uid via the `firebase` identity; read state persisted on `ConversationParticipant.last_read_message_id` / `last_read_at` |
| `POST /config/channels`, `PUT /channels/{key}` | `AppConfig` key-value rows (key `"channels"` / channel key), projected by the worker to Firestore `config/<key>` (the outbox event carries the key as `_doc_id`, so the document id is the key, not the row id) |
| `PUT /users/{telegram_id}` (bot only, service token) | Upsert by the `telegram` identity — the path id is a Telegram numeric id, NOT the internal user id; creates user + identity + role when absent |
| `PATCH /users/me`, `POST /users/me/telegram-profile` | Self-profile edit (same rules as `PATCH /users/{id}`) and Telegram-identity linking (409 when the Telegram id belongs to another user; a requested role is applied only if already held or the caller is an admin) |
| `POST /grades`, `POST /announcements` with `teacher_telegram_id` | **Service principal only (bot mirror):** the bot asserts the Telegram id of the teacher it acts for; the backend resolves it to a Teacher row (unknown ids fall back to the derived teacher, never fail the mirror). Human callers cannot assert another teacher — the field is ignored for them. |
| `POST /students` (duplicate `user_id`) | 409 Conflict ("Student profile already exists for this user"), not a 500 unique-violation; the bot client re-lists on 409. |
| `POST /notifications` → `notification.created` outbox event | Carries the client's JSON `payload` (`fileId`, `fromUid`) so the worker can project the `fileNotifications` doc; mark-read / read-all publish `notification.updated` (`read: true`) per notification. |

Enforcement points (defence in depth — each layer must hold on its own):

1. **Backend API**: verifies the Firebase ID token on every request
   (except `/api/health` and the login-request endpoints), loads the
   caller from Postgres, and checks `role`/`status`/ownership before
   acting. Telegram session tokens are accepted only where the bot
   contract defines them, and only while `approved` and unexpired.
2. **Firestore rules**: default-deny; read predicates mirror §4.2;
   client writes to domain collections removed in v4.
3. **Postgres**: the app connects with one credential, but row-level
   safety comes from the backend's checks + audit logging, not from
   trusting the client. (Row-level security in Postgres is a future
   hardening step, not a v4 requirement — see `SECURITY_AUDIT.md`.)

## 6. Sync guarantees + failure modes

The outbox pattern gives these guarantees — and these limits. Be honest
about both.

**Guaranteed (by design):**

- **Atomicity**: domain write + outbox row commit together. A crash
  between "saved" and "queued" is impossible by construction.
- **At-least-once delivery**: the worker retries a `pending`/`failed`
  row until it is marked `sent` (or `dead` after N attempts). A row is
  never silently dropped.
- **Ordering per aggregate**: the worker processes rows for one
  aggregate (e.g. one grade, one user) in `created_at` order, so the
  read-model never applies an older state over a newer one for the same
  document. Ordering *across* aggregates is not guaranteed and is not
  needed.

**Not guaranteed (know the limits):**

| Failure mode | What happens | Operator / user impact | Mitigation |
|---|---|---|---|
| Sync worker down / Render free service asleep | Outbox rows pile up as `pending`; Firestore goes stale | App shows old lists; writes still succeed in Postgres and appear after the worker recovers | Worker restarts pick up pending rows; monitor `pending` count and oldest age; free-tier sleep means first sync after idle is slow |
| Firestore write fails transiently | Row stays `failed`, `attempts` increments, retried with back-off | Temporary staleness | Retry + alert after N failures |
| Firestore write fails permanently (bad payload, permission) | Row marked `dead` after max attempts; never retried automatically | That document stays stale/missing in the app until fixed | Dead-letter inspection (`SELECT * FROM outbox WHERE status='dead'`), fix cause, reset row to `pending` |
| Duplicate delivery (worker crash after Firestore write, before marking `sent`) | Same event applied twice | Must be harmless: Firestore writes are idempotent (set-by-document-ID with full payload, not increments) | Sync worker must use idempotent writes; never use counters/increments in mirrored documents |
| Backend down, bot in degraded mode | Bot falls back to local SQLite (v3.1 path) if configured | Writes made in degraded mode on Render are **lost on restart** (no persistent disk) and never reach Postgres | Degraded mode is notify/read-only on Render; full degraded writes only on a local machine with a real disk. See `SECURITY_AUDIT.md` §4 (R-04) |
| Postgres free-tier expiry / deletion | All system-of-record data gone unless backed up | Total data loss | Paid Postgres plan + backups before trusting it (see `DEPLOYMENT_GUIDE.md`) |
| Firebase ID token expired mid-session | Backend returns 401; app refreshes the token and retries once | Brief re-login prompt if refresh fails | App must handle 401 by refreshing, not by retrying with the same token |
| Clock skew / session TTL | Login codes/sessions older than 10 min rejected | User must request a new code | By design; no workaround |

**Recovery runbook (summary; full version in `DEPLOYMENT_GUIDE.md`):**

1. Check backend health: `GET /api/health` on `kism-backend`.
2. Check outbox backlog: count `pending`/`failed`/`dead` rows and the
   oldest `created_at`.
3. Check worker logs on Render (`kism-sync`) for the failing row's error.
4. Fix the cause (permissions, payload, Firestore rules), reset `dead`
   rows to `pending`, restart the worker if needed.
5. Verify a canary write (create a test announcement as admin) appears
   in the app within the poll interval.

## 7. Repository layout (v4)

```
kism-bot-flutter/
├── kism.bot                  # Telegram bot (v4: backend client)
├── requirements.txt          # bot deps (aiogram, aiosqlite, aiohttp, firebase-admin)
├── backend/                  # (v4, sibling track) FastAPI + Alembic + worker
│   ├── app/                  # API, models, auth, outbox, sync worker
│   ├── alembic/              # migrations
│   ├── requirements.txt
│   └── tests/                # backend tests (run in CI when present)
├── kism_app/                 # Flutter app (v4: Firestore read-only)
│   ├── lib/                  # services read Firestore / call backend API
│   ├── test/                 # 125 Flutter tests (v3.1.0)
│   └── firebase/
│       ├── firestore.rules   # (v4, sibling track) rewritten, default-deny
│       └── test/             # (v4, planned) rules unit tests
├── .github/workflows/build-apk.yml   # CI (this track)
├── render.yaml               # Render blueprint: backend + worker + bot + Postgres
├── SYSTEM_ARCHITECTURE.md    # this file
├── DEPLOYMENT_GUIDE.md       # production setup, secrets, cutover, backup, rollback
├── SECURITY_AUDIT.md         # audit findings + residual risks
└── README.md                 # overview + v4 section
```

## 8. Open design questions (for the coordinator, not assumed)

1. Exact Alembic DDL (column types, indexes, constraints) — owned by
   the backend track; this doc's §4.1 is the intended mapping only.
2. Whether the bot keeps any local SQLite write path in v4, or becomes
   purely a backend client with degraded mode disabled on Render.
3. Whether Postgres row-level security is added later, or backend
   checks + audit logging remain the only enforcement.
4. Sync-worker poll interval and dead-letter alerting (currently
   `SYNC_POLL_SECONDS=10`, no alerting wired up — see
   `SECURITY_AUDIT.md` §4, R-05).
