# KISM Ecosystem Backend (v4)

Central FastAPI backend for the 3AM3 / KISM ecosystem. It is the single
source of truth; the Flutter app and the Telegram bot talk to it over
HTTP, and Firestore is a read projection written **only** by the outbox
worker — never by clients.

## Architecture

```
Flutter app ─┐
             ├─► Backend API (FastAPI) ─► PostgreSQL (source of truth)
Telegram bot ┘                                  │
                                                ▼
                                     outbox_events (same txn)
                                                │
                                                ▼
                                     Worker ─► Firestore (projection)
```

Flow: a domain change and its outbox event are written in **one**
transaction (`app/outbox.py`). The worker (`worker.py`) polls pending
events, writes them to Firestore with retries + exponential backoff,
and marks failures dead after N attempts. Clients read Firestore for
live data and call this API for writes.

## Run locally

```bash
python -m venv .venv && source .venv/bin/activate
pip install -r backend/requirements.txt
cp .env.example .env   # edit DATABASE_URL etc.
cd backend
uvicorn app.main:app --reload --port 8000
```

Local dev uses SQLite (`DATABASE_URL=sqlite:///./kism_dev.db`).
Production uses PostgreSQL (Render Postgres).

## Migrations

```bash
cd backend
alembic upgrade head        # apply
alembic downgrade -1        # rollback — DROPS v4 tables, back up first!
alembic revision --autogenerate -m "describe change"
```

## Environment variables

| Variable | Required | Description |
| --- | --- | --- |
| `APP_ENV` | no | `development` / `staging` / `production` |
| `SECRET_KEY` | yes (prod) | App secret (change-me default is dev-only) |
| `DATABASE_URL` | yes | `sqlite:///./kism_dev.db` locally; `postgresql://…` in prod |
| `FIREBASE_PROJECT_ID` | for Firebase auth | e.g. `am3-9b8a6` |
| `FIREBASE_SERVICE_ACCOUNT_JSON` | for Firebase auth | Full service-account JSON string |
| `FIREBASE_SERVICE_ACCOUNT_PATH` | alt. to above | Path to the service-account JSON file |
| `TELEGRAM_BOT_TOKEN` | for Telegram login | Bot token (WebApp initData HMAC) |
| `CORS_ORIGINS` | no | Comma-separated allowed origins |
| `BACKEND_URL` | no | Public URL of this API |
| `ADMIN_IDS` | no | Comma-separated Telegram admin IDs |
| `STORAGE_CONFIGURATION` | no | e.g. `telegram-channel` |
| `OUTBOX_POLL_INTERVAL_SECONDS` | no | Worker poll interval (default 5) |
| `OUTBOX_MAX_ATTEMPTS` | no | Attempts before dead-letter (default 5) |
| `OUTBOX_BATCH_SIZE` | no | Events per worker batch (default 50) |

## Auth — degraded mode

Firebase ID-token verification needs a service account. When none is
configured the backend **still starts**, logs a warning, and:
- `/auth/firebase` returns **503** (never silently accepts a token);
- Telegram WebApp login (`/auth/telegram`) keeps working;
- the worker idles and leaves outbox events pending.

Never commit a service-account JSON. Provide it via the Render env var
`FIREBASE_SERVICE_ACCOUNT_JSON` or a mounted secret file.

## Rate limiting

slowapi with an in-memory store (default 300 req/min per IP). This does
not share across replicas and resets on restart — acceptable for the
single Render free instance; use Redis-backed limiting for multi-replica
production.

## Testing

```bash
cd backend
pytest -v
```

Tests run against in-memory SQLite. **PostgreSQL was NOT tested
against a live instance on this VM (none exists)** — the SQLAlchemy
code is dialect-agnostic, but run `alembic upgrade head` against a
real Postgres before cutover.

## Layout

```
backend/
  app/
    main.py          create_app + router wiring
    config.py        env-driven settings
    database.py      SQLAlchemy engine/session (sqlite fallback)
    models.py        all tables
    schemas.py       Pydantic v2 request/response models
    auth.py          Firebase + Telegram WebApp auth
    rbac.py          role dependencies
    outbox.py        transactional outbox publish
    middleware.py    request-id, rate limit, safe errors
    routers/         auth, users, students, teachers, classes,
                     subjects, grades, lessons, announcements,
                     files, conversations/messages, notifications,
                     admin, health
    services/        audit log, file-metadata validation
    repositories/    thin shared lookups
  worker.py          outbox -> Firestore projector
  alembic/           env.py + 0001_initial migration
  scripts/
    migrate_sqlite_to_postgres.py
  tests/             unit + API + authz + outbox tests
```

## API overview

| Prefix | Who | What |
| --- | --- | --- |
| `GET /health`, `/api/health` | anyone | Liveness (Render health check) |
| `/auth/*` | anyone | Firebase / Telegram login, `/me` |
| `/users` | admin / self | CRUD, role assignment (admin-only) |
| `/students`, `/teachers` | teacher+ | Profiles |
| `/classes`, `/subjects` | teacher+ read, admin write | Reference data |
| `/grades` | teacher+ write, student reads own | Grades; teachers edit only their own |
| `/lessons`, `/announcements` | teacher+ | Content |
| `/files` | teacher+ | File metadata (bytes stay in Telegram) |
| `/conversations`, `/notifications` | authenticated | Chat + notifications |
| `/admin/*` | admin | Audit logs, sync-status monitoring, approve/ban |
