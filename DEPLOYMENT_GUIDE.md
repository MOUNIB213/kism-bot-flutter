# DEPLOYMENT_GUIDE.md — 3AM3 / KISM Ecosystem v4

> Read `SYSTEM_ARCHITECTURE.md` first for the design. This guide is the
> operational companion: exact variable names, exact manual steps, and
> the honest limits of the free tier. **Placeholder values only — no real
> secret appears in this file or anywhere in the repo.**

## 1. Prerequisites (manual steps the user must do)

These cannot be done by the assistant (no GitHub/Render/Firebase access
from this worktree). Each is also listed in §10.

1. **GitHub repo access** — push the v4 branches and merge to `main`.
2. **Re-set the four signing secrets** (known-wrong since CI run #19).
3. **Firebase service-account JSON** — create it, paste it as a Render
   secret (never in git).
4. **Render account + blueprint deploy** — Postgres + 3 services.
5. **Run migrations** (`alembic upgrade head`) against the Render Postgres.
6. **SQLite → Postgres cutover** — export v3.1 data, import, verify.
7. **Install the CI-built APK** on a real device and test login end to end.

## 2. Render — Postgres + services

### 2.1 Deploy from `render.yaml`

Option A — Blueprint (recommended):

```bash
# From a machine with the Render CLI, or use the dashboard:
# Render Dashboard → New → Blueprint → connect MOUNIB213/kism-bot-flutter
# → pick render.yaml → Apply. Then set the sync:false env vars below.
```

Option B — Dashboard manually: create a PostgreSQL instance named
`kism-postgres`, a Python web service `kism-backend` (root `backend/`,
start `uvicorn app.main:app --host 0.0.0.0 --port $PORT`), a Python
worker `kism-sync` (root `backend/`, start `python -m worker`),
and keep the existing `kism-bot` web service (`WEB_PORT=$PORT python3
kism.bot`, health check `/api/health`).

### 2.2 Free-tier limits — honest version

- **No persistent disk on free web services.** Local files (SQLite,
  uploads, logs) are lost on restart/redeploy. State lives in Postgres
  + Firestore + the Telegram storage channel only.
- **Free Postgres is trial-grade**: limited storage and an expiry window
  (Render deletes free databases after their trial period — check the
  expiry date shown on the database dashboard for your instance).
  **Do not trust it with production data you cannot lose.** Upgrade to
  a paid Postgres plan (with automated backups) before real use.
- **Free web services sleep after inactivity**; the first request after
  idle can take ~30–60 s. The app and bot must tolerate a slow first
  `/api/health`.
- **No SLA, no guaranteed uptime.** Treat Render free as staging/demo.

### 2.3 Environment variables

Set every `sync: false` value in the Render dashboard (service →
Environment), never in `render.yaml` or git. `DATABASE_URL` is wired
automatically from the `kism-postgres` database (`fromDatabase`).

**`kism-backend` (FastAPI):**

| Variable | Value (placeholder / example) | Notes |
|---|---|---|
| `DATABASE_URL` | *(auto from `kism-postgres`)* | Do not set by hand |
| `FIREBASE_SERVICE_ACCOUNT_JSON` | `{"type":"service_account","project_id":"am3-9b8a6", … }` (whole JSON, one string) | Create in §3; required for ID-token verification |
| `BOT_TOKEN` | `<telegram-bot-token>` | Only if the backend sends Telegram messages directly |
| `ADMIN_IDS` | `123456789,987654321` | Comma-separated Telegram user IDs of bot admins |
| `BACKEND_ENV` | `production` | |
| `CORS_ORIGINS` | `https://kism-backend.onrender.com` (comma-separated) | Restrictive in prod; never `*` with credentials |
| `BACKEND_SERVICE_TOKEN` | *(long random string, `sync: false`)* | Server-to-server token the bot sends as `Bearer`; **must be the same value as on `kism-bot`**. Generate with `python -c "import secrets; print(secrets.token_urlsafe(48))"`. Never commit it, never ship it in the app. Empty = bot mirror writes rejected |
| `PYTHON_VERSION` | `3.12` | |

**`kism-sync` (worker):**

| Variable | Value | Notes |
|---|---|---|
| `DATABASE_URL` | *(auto from `kism-postgres`)* | |
| `FIREBASE_SERVICE_ACCOUNT_JSON` | *(same JSON as backend)* | Needs Firestore write access |
| `SYNC_POLL_SECONDS` | `10` | Seconds between outbox sweeps |
| `PYTHON_VERSION` | `3.12` | |

**`kism-bot` (Telegram bot):**

| Variable | Value | Notes |
|---|---|---|
| `BOT_TOKEN` | `<telegram-bot-token>` | From @BotFather |
| `ADMIN_IDS` | `123456789,987654321` | Same list as backend |
| `BACKEND_URL` | `https://kism-backend.onrender.com` (no trailing slash) | v4: bot calls the backend |
| `BACKEND_SERVICE_TOKEN` | *(same long random string as on `kism-backend`, `sync: false`)* | Sent as `Authorization: Bearer <token>` on the bot's mirror writes; without it (or with a different value) the backend rejects every mirror write |
| `DB_PATH` | `kism_local.db` | Degraded-mode fallback only; **not durable on Render free** |
| `FIREBASE_SERVICE_ACCOUNT_JSON` | *(same JSON)* | Enables Firebase ID-token verification for the file pipe; bot works Telegram-only without it |
| `PYTHON_VERSION` | `3.12` | |

## 3. Firebase service-account JSON

**Where to create it (Firebase console):**

1. Go to the Firebase console → project `3AM3` (`am3-9b8a6`) →
   Project settings → Service accounts.
2. Click **Generate new private key** → download the JSON file.
3. **Keep that file on your machine only.** Never commit it, never paste
   it into a chat, never upload it to GitHub. The CI secret-leak guard
   (`.github/workflows/build-apk.yml`) fails the build if a
   service-account JSON is tracked.

**Where to paste it:**

- **Render** (runtime use): for each of `kism-backend`, `kism-sync`,
  `kism-bot` → Environment → add `FIREBASE_SERVICE_ACCOUNT_JSON` →
  paste the *entire file contents* as the value (one long string).
  Rotate it (generate a new key, update Render, delete the old key)
  if it is ever exposed.
- **Local development**: set `FIREBASE_SERVICE_ACCOUNT_PATH` to the
  file's path on your machine, or `FIREBASE_SERVICE_ACCOUNT_JSON` to
  its contents in your local `.env` (which is git-ignored). Never put
  the path of a shared/cloud-synced folder in a committed file.
- **GitHub**: the service-account JSON is **not** a GitHub Secret for
  this repo — CI does not need it (the APK build only needs the six
  `FIREBASE_*` *client* config values, §4). Do not add it to GitHub.

Minimum IAM role for the service account: it must be able to verify ID
tokens (Firebase Admin SDK default) and read/write the Firestore
collections listed in `SYSTEM_ARCHITECTURE.md` §4.2. Use the default
Firebase Admin SDK service account; do not grant it Owner on the GCP
project.

## 4. GitHub Secrets (CI)

Repo → Settings → Secrets and variables → Actions. **Ten secrets.**

**Signing (4) — ⚠️ CURRENTLY KNOWN-WRONG, must be re-set:**

| Secret | Contents |
|---|---|
| `KEYSTORE_BASE64` | `base64` of the release keystore file (no line breaks: `base64 -w0 android/app/release.keystore`) |
| `KEYSTORE_PASSWORD` | Keystore (store) password |
| `KEY_ALIAS` | Key alias |
| `KEY_PASSWORD` | Key password |

History: CI run #19 failed at `:app:packageRelease` with "keystore
password was incorrect" — the four values stored in GitHub do not match
the keystore. A fresh keystore backup v2 was prepared 2026-12-05; **the
user must re-set all four secrets from that backup**. Until then every
APK from CI is **debug-signed** (the workflow warns loudly; see the
header comment in `.github/workflows/build-apk.yml`). A debug-signed
APK must never be distributed as an update to release-signed installs.

How to re-set (Termux / any machine with the backup):

```bash
base64 -w0 /path/to/release.keystore   # copy the single-line output
# Paste it as KEYSTORE_BASE64, and the three passwords/alias as the
# other three secrets, in the repo Settings page. Verify by pushing a
# commit and watching the CI run: the "Restore release keystore" step
# must print "Release keystore restored from secrets." and no
# debug-signing warning may appear at the end of the build step.
```

**Firebase client config (6)** — from Firebase console → Project
settings → Your apps → Web app (same values as the v3.1 setup):

| Secret | Contents (example placeholder) |
|---|---|
| `FIREBASE_API_KEY` | `AIza…` (web API key) |
| `FIREBASE_AUTH_DOMAIN` | `am3-9b8a6.firebaseapp.com` |
| `FIREBASE_PROJECT_ID` | `am3-9b8a6` |
| `FIREBASE_STORAGE_BUCKET` | `am3-9b8a6.appspot.com` |
| `FIREBASE_MESSAGING_SENDER_ID` | `<numeric sender id>` |
| `FIREBASE_APP_ID` | `1:<…>:web:<…>` |

These are *client* config values (safe to ship in the app; they are
injected at build time and never committed). If any is missing, CI
builds in stub mode (Telegram login only) and warns.

## 5. Migrations

```bash
# Locally, against the Render Postgres (get DATABASE_URL from the
# Render dashboard → kism-postgres → External Database URL):
cd backend
export DATABASE_URL='postgres://<user>:<password>@<host>/<db>'
alembic upgrade head
alembic current        # must show the latest revision as (head)
```

Rules:

- Migrations are the **only** way schema changes reach Postgres. Never
  hand-edit the Render database schema.
- `0002_contract_fix` (2026-12-05): adds the `app_config` key-value
  table (behind `POST /config/channels` and `PUT /channels/{key}`) and
  the `conversation_participants.last_read_message_id` / `last_read_at`
  read-receipt columns (behind `POST /chats/{id}/read`). It uses batch
  mode for the participant columns because SQLite cannot add a
  foreign-key column with plain `ALTER TABLE`. Run `alembic upgrade
  head` after deploying it — the new routes 500 until it is applied
  (the tables/columns do not exist yet).
- Every migration must be reversible (`alembic downgrade -1` works) or
  say so in its message. Test `upgrade head` + `downgrade -1` +
  `upgrade head` locally before pushing.
- The backend must refuse to start (fail loudly, not silently serve)
  if its expected migration head does not match the database — confirm
  this behaviour in the backend track before first deploy.

## 6. SQLite → Postgres cutover (v3.1 → v4)

v3.1 data lives in `kism_local.db` (SQLite) on the operator's machine /
old host, plus Firestore. v4's system of record is Postgres.

1. **Freeze writes**: announce downtime; stop the old bot (or set it
   read-only) so no new rows appear mid-export.
2. **Export** (from the machine holding `kism_local.db`):
   `sqlite3 kism_local.db .dump > kism_v31_dump.sql`, and keep a copy
   of the file itself (`cp kism_local.db kism_local.v31-backup.db`).
3. **Transform**: map the SQLite tables to the Postgres schema
   (`SYSTEM_ARCHITECTURE.md` §4.1): `users`, `channels`, `files`,
   `grades`, `announcements`, `auth_sessions`. Notes:
   - `users` gains `firebase_uid` (nullable — backfill from
     `identities` where a link exists; Telegram-only users keep NULL).
   - `files.firebase_uid` backfills the same way.
   - `auth_sessions` rows are **not** migrated (they are short-lived
     login sessions; users simply log in again). Do not import old
     session tokens.
   - `channels` maps to the backend's channel config (confirm the
     target table/keys with the backend track before importing).
4. **Import** into the Render Postgres (via `psql` with the external
   URL, or a one-off migration script in `backend/`), then run
   `alembic upgrade head` if the import predates any migration.
5. **Verify** (do not skip): row counts per table old vs. new; spot
   check 5 users, 5 files, 5 grades; log in as a student and a teacher
   in the app and confirm grades/files/announcements render; create a
   test announcement as admin and confirm it appears in the app (this
   also proves the outbox → Firestore path).
6. **Firestore backfill**: after Postgres is authoritative, let the
   sync worker rebuild the read-model (or run the worker's backfill
   command if the backend track provides one) and compare document
   counts per collection against Postgres.
7. **Keep the SQLite backup** for at least 30 days. Only delete it
   after a week of clean v4 operation.

## 7. Run locally

```bash
# Backend (needs Postgres; use a local Postgres or a free local Docker one)
cd backend
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
export DATABASE_URL='postgresql://postgres:postgres@localhost:5432/kism'
export FIREBASE_SERVICE_ACCOUNT_PATH="$HOME/.secrets/kism-service-account.json"
alembic upgrade head
uvicorn app.main:app --reload --port 8000

# Sync worker (second terminal)
cd backend
python -m worker

# Bot (third terminal) — points at the local backend
pip install -r requirements.txt
export BOT_TOKEN='<telegram-bot-token>' ADMIN_IDS='<your-telegram-id>'
export BACKEND_URL='http://127.0.0.1:8000'
export BACKEND_SERVICE_TOKEN='<same-long-random-value-as-backend>'
python3 kism.bot

# Flutter app
cd kism_app
flutter pub get
flutter test
flutter run   # point the app at http://10.0.2.2:8000 (emulator) or your LAN IP
```

## 8. Deploy

1. Merge all v4 tracks to `main` (after the Phase 16 checklist, §9).
2. Push — Render auto-deploys `kism-backend`, `kism-sync`, `kism-bot`
   from `render.yaml`; GitHub Actions builds the APK.
3. Run migrations (§5) **before** the new backend serves traffic if a
   deploy introduced a new migration (or use Render's pre-deploy
   command if configured — confirm with the backend track).
4. Smoke-test: `GET https://kism-backend.onrender.com/api/health`
   → `{"status":"ok", …}`; log in via the app; create a test
   announcement; confirm it appears.
5. Only then share the APK: download the `3am3-app-release-apk`
   artifact from the green CI run, confirm the run shows the
   release-signing message (not the debug warning), and distribute it.

## 9. Phase 16 acceptance checklist

*Phase 16 = CI/devops + docs acceptance for the v4 rebuild. Each item
is marked **pass / fail / unverified** with the evidence obtained in
this worktree. Nothing is marked pass without evidence actually
obtained here.*

| # | Check | Result | Evidence / note |
|---|---|---|---|
| 1 | Workflow YAML parses | **Pass** | `python3 -c "import yaml; yaml.safe_load(...)"` on `.github/workflows/build-apk.yml` — output quoted in §11. Same for `render.yaml`. |
| 2 | Workflow covers format, analyze, test, secret guard, Gradle cache, build retry (3×), artifact upload | **Pass** | Inspected in the file: `dart format --set-exit-if-changed`, `flutter analyze`, `flutter test`, leak-guard loop, `actions/cache` for `~/.gradle`, shell retry loop `until flutter build apk --release` (3 attempts, 60 s sleep), `upload-artifact` name `3am3-app-release-apk`. |
| 3 | Python tests + rules tests guarded so CI stays green before sibling tracks land | **Pass** | `hashFiles('backend/tests/**')`, `hashFiles('tests/**')`, `hashFiles('firebase.json')` guards present. Verified by reading the file; **not** executed (no Actions runner here). |
| 4 | Signing behaviour documented + warns on debug fallback | **Pass** | Header comment in the workflow + §4 above + `RELEASE_SIGNED` env + `::warning::` on debug fallback. |
| 5 | CI run goes green (format/analyze/test/build) | **Unverified** | No GitHub Actions runner in this worktree; no GitHub access. Requires a push + a green run. |
| 6 | APK built by CI, release-signed | **Unverified** | No APK was built here. Blocked on (a) a green CI run and (b) the user re-setting the four signing secrets (known-wrong since run #19). |
| 7 | Flutter tests pass (125 in v3.1.0) | **Unverified here** | `flutter test` was not run in this worktree (Flutter SDK exists at `~/sdks/flutter`, but this track's scope is CI/docs and the app tree is owned by a sibling track; running the suite here would test the v3.1 tree, not the rewired v4 app). Must pass in CI after the rewired app lands. |
| 8 | Python backend tests pass | **Unverified** | `backend/` does not exist in this worktree (sibling track). CI guard skips the step until it lands. |
| 9 | Firestore rules tests pass | **Unverified** | No `firebase.json` / `kism_app/firebase/test/` in this worktree (sibling track); CI guard skips until they land. No emulator run here. |
| 10 | `render.yaml` parses and declares backend + worker + bot + Postgres | **Pass** | YAML parse output quoted in §11; services `kism-backend`, `kism-sync`, `kism-bot` + database `kism-postgres` present in the file. |
| 11 | Render deploy succeeds; `/api/health` answers on backend + bot | **Unverified** | No Render access from this worktree. Requires a blueprint deploy + curl checks. |
| 12 | Migrations run cleanly (`alembic upgrade head`) | **Unverified** | No live Postgres here; no `backend/` in this tree. |
| 13 | SQLite → Postgres cutover verified (row counts + login smoke test) | **Unverified** | Cutover procedure written (§6); no data or database available here to run it against. |
| 14 | Service-account JSON created + set as Render secret, never in git | **Unverified** | Manual user step (§3). The CI leak-guard fails the build if such a file is tracked; that guard itself was not executed in CI. |
| 15 | Signing secrets re-set (4/4) | **Fail (known)** | CI run #19: "keystore password was incorrect". User must re-set from the fresh keystore backup v2. This is the single blocking item for a trustworthy release APK. |
| 16 | Docs complete: architecture, deployment, security audit, README v4 section | **Pass** | `SYSTEM_ARCHITECTURE.md`, `DEPLOYMENT_GUIDE.md` (this file), `SECURITY_AUDIT.md`, README v4 section — all present in this branch. |
| 17 | No secret committed in this branch | **Pass** | `git ls-files` shows no `DATABASE_GUIDE.md` / `*.keystore` / `key.properties` / service-account JSON; `git status` clean apart from this track's files. Re-check with the CI leak-guard after push. |

**Bottom line:** docs + workflow/render YAML are done and parse-clean;
everything that needs GitHub Actions, Render, Postgres, Firebase, or
the user's secrets is **unverified** and listed above with its blocker.
The release APK is blocked on checklist item 15 (signing secrets).

## 10. Manual steps the user must do (checklist)

- [ ] Re-set the four GitHub signing secrets from the fresh keystore
      backup v2 (§4). **Blocking for a release APK.**
- [ ] Create the Firebase service-account JSON and paste it as
      `FIREBASE_SERVICE_ACCOUNT_JSON` on all three Render services (§3).
- [ ] Deploy the Render blueprint (`render.yaml`) and set all
      `sync: false` env vars (§2.3).
- [ ] Run `alembic upgrade head` against the Render Postgres (§5).
- [ ] Perform the SQLite → Postgres cutover and verify row counts (§6).
- [ ] Push v4 to `main`, watch the CI run go green, and confirm the
      release-signing message (not the debug warning) in the log.
- [ ] Download the `3am3-app-release-apk` artifact, install on a real
      device, test login (Telegram code + approve button, email, Google),
      grades, files, announcements, and admin approval end to end.
- [ ] Upgrade Render Postgres to a paid plan with backups before
      trusting it with production data (§2.2).

## 11. Backup / restore

- **Postgres (paid plan):** enable Render's automated backups; before
  any migration, take a manual snapshot (`pg_dump`). Restore:
  `pg_restore` / `psql < backup.sql` into a fresh database, then point
  `DATABASE_URL` at it and restart the backend + worker.
- **Postgres (free plan):** there are no automated backups — take a
  manual `pg_dump` before every deploy that touches the schema, and
  keep the dump off Render. If the free database expires, the data is
  gone; the dump is the only recovery.
- **Firestore:** the read-model is rebuildable from Postgres via the
  sync worker's backfill — it is not backed up separately. (If the
  backend track provides an export command, record it here.)
- **SQLite v3.1 backup:** keep `kism_local.v31-backup.db` + the `.dump`
  for 30 days after cutover (§6.7).
- **Keystore:** the release keystore backup v2 (and its passwords) must
  exist in at least two places the user controls. Losing it means a new
  app identity — existing installs cannot update.

## 12. Rollback

| Situation | Rollback |
|---|---|
| Bad backend deploy | Render dashboard → `kism-backend` → Roll back to the previous deploy; if the deploy included a migration, `alembic downgrade -1` first (only if the migration is reversible — §5). |
| Bad bot deploy | Same on `kism-bot`; the bot is stateless in v4 (state is in Postgres), so rolling back the code is safe. |
| Bad sync worker deploy | Roll back `kism-sync`; outbox rows stay `pending` and are picked up by the old worker. No data loss. |
| Bad migration (data) | Restore from the pre-migration `pg_dump` (§11), then `alembic stamp` to the matching revision. Do not hand-edit rows to "fix" a migration. |
| Bad APK released to users | Do not ship a debug-signed APK as a fix. Ship the next release-signed build with a higher `versionCode`; users on the bad build update normally. If the bad build was debug-signed, affected users must uninstall and reinstall (signature mismatch) — say so explicitly. |
| Firestore read-model corrupt | Stop the worker, fix the cause, truncate the affected collections (or delete the bad documents), re-run the backfill from Postgres. |

## Appendix — YAML validation output (this worktree)

Run in `/tmp/kism-tracks/ci-docs`, Python 3.12.3, PyYAML 6.0.1:

```
$ python3 -c "import yaml; yaml.safe_load(open('.github/workflows/build-apk.yml')); yaml.safe_load(open('render.yaml')); print('YAML OK: build-apk.yml + render.yaml parse cleanly')"
YAML OK: build-apk.yml + render.yaml parse cleanly
```

(The exact command and its output are recorded in the commit message
of the commit that adds these files. CI itself was not run here.)
