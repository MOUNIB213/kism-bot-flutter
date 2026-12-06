# SECURITY_AUDIT.md — 3AM3 / KISM Ecosystem v4

> Scope and method. This audit is **my own inspection** by the CI/docs
> track (Track 6), done in the worktree at base commit `2cfe4a8`
> (v3.1.0). I read: `kism_app/firebase/firestore.rules` (whole file),
> `kism.bot` (auth flows, `init_firebase_admin`, `auth_user`,
> `api_auth_*`, `cors_middleware`, `init_db`, admin endpoints),
> `kism_app/lib/services/*.dart` + `kism_app/lib/config/*.dart`
> (token handling), `kism_app/android/app/build.gradle.kts` (signing
> fallback), `.gitignore` + `kism_app/.gitignore`, `render.yaml`, and
> the CI workflow. I did **not** run the Firebase emulator, a live
> Postgres, Render, or GitHub Actions, and I did not review the sibling
> tracks' new code (`backend/`, refactored bot, rewired app, rewritten
> rules) because it does not exist in this worktree. Findings about v4
> behaviour are therefore marked **(v4, planned)** and must be
> re-verified once those tracks land. A sibling audit track is producing
> `AUDIT.md` in parallel; its findings are **not** in this file — see
> §7, "Findings from the full audit (to be merged by coordinator)".

## 1. Severity scale

- **Critical** — exploitable now, data breach / account takeover / secret
  exposure. Fix before any production deploy.
- **High** — exploitable with moderate effort, or a safety control that is
  missing entirely. Fix in v4 before cutover.
- **Medium** — real weakness, needs a plausible attacker or a mistake to
  bite. Fix in v4 or record an accepted risk with an owner.
- **Low** — hardening / hygiene. Fix opportunistically.

## 2. Findings fixed (or designed to be fixed) in v4

| # | Issue (v3.1) | Severity | Fix in v4 |
|---|---|---|---|
| F-01 | Two sources of truth (SQLite + Firestore) could drift; clients wrote Firestore directly | High | Single system of record (Postgres via backend); Flutter Firestore read-only; sync worker is the only Firestore writer (`SYSTEM_ARCHITECTURE.md` §2) |
| F-02 | Firestore client writes to domain collections (e.g. any authenticated user could create `classFiles`, `fileNotifications`; `identities` readable by any authenticated user incl. anonymous) | High | Rewritten rules (sibling track): default-deny, client writes to domain collections removed; read predicates kept |
| F-03 | No server-side RBAC on the bot API beyond token presence — several endpoints trusted the caller's SQLite row without re-checking role | High | Backend verifies Firebase ID token + loads role from Postgres + checks ownership/role per endpoint (v4, planned) |
| F-04 | No audit trail: no `audit_log` anywhere in bot or app (verified: `grep audit` over `kism.bot` + `kism_app/lib/services/` returns nothing) | Medium | `audit_log` table in Postgres (planned); admin actions (role/status change, ban, grade delete) must write a row |
| F-05 | Secret files could be committed by accident (root `.gitignore` only listed `DATABASE_GUIDE.md`) | Medium | CI secret-leak guard in `.github/workflows/build-apk.yml` fails the build if `DATABASE_GUIDE.md` / `*.keystore` / `key.properties` / service-account JSON / `.env` is tracked; keystore + `key.properties` already git-ignored in `kism_app/.gitignore` (verified) |
| F-06 | Debug-key silent fallback: an APK built without signing secrets looked identical to a release build | Medium | Workflow now sets `RELEASE_SIGNED`, prints a loud `::warning::` on debug fallback, and `DEPLOYMENT_GUIDE.md` forbids distributing it as an update |
| F-07 | **Backend↔client API contract mismatch (found by the integrator, fixed 2026-12-05):** the Flutter app and bot called `/api/v1/...` but the backend mounted every router at root (every client backend call 404'd); the bot sent a `Bearer` service token the backend had no setting or auth path for (bot calls would have failed 401/503); 20+ client-called routes did not exist (admin reject/unban/PATCH, teachers sync/delete, config/channels, streams/subjects, chats/read, notifications read-all, users me/telegram-profile, bot user upsert, channels upsert); `render.yaml` started the sync worker as `python -m app.sync_worker` (no such module — the worker is `backend/worker.py`, run as `python -m worker`) | High | All business routers mounted under `/api/v1` (health kept at root + `/api/health` + `/api/v1/health`); `BACKEND_SERVICE_TOKEN` setting + constant-time service-token auth as a dedicated admin-scope service principal (fail closed when unset); all missing routes added with outbox events; worker startCommand fixed; `backend/tests/test_contract.py` enumerates every client-called route and asserts non-404 (see `SYSTEM_ARCHITECTURE.md` §5.1) |

## 3. Findings — open (verify / fix before production)

### A-01 — CORS `Access-Control-Allow-Origin: *` on the bot API (High)

Evidence: `kism.bot`, `cors_middleware` — every response, including
authenticated ones, carries `Access-Control-Allow-Origin: *` plus
`Allow-Methods: GET, POST, PUT, DELETE, OPTIONS` and
`Allow-Headers: Content-Type, Authorization`.

Impact: any website the user visits can make cross-origin requests to
the bot API with the user's session token (if the token is reachable
from that origin's JS — e.g. via a stored token in localStorage — or
via a confused-deputy flow). `*` plus `Authorization` is the worst
combination: it tells browsers the API is intentionally public.

Fix (v4): the backend must send a restrictive `CORS_ORIGINS` list
(exact origins, set via env — see `render.yaml` / `DEPLOYMENT_GUIDE.md`
§2.3), never `*` when credentials/`Authorization` are involved. The
bot's `*` must be removed when it becomes a backend client; if the bot
keeps any HTTP surface, it gets the same allow-list.

### A-02 — No rate limiting anywhere (High)

Evidence: `grep -i "rate\|throttle"` over `kism.bot` and
`kism_app/lib/services/*.dart` returns nothing; no rate-limit
middleware, no per-IP or per-account throttling observed.

Impact: unlimited login-code guesses (see A-03), unlimited auth-request
spam (each request sends the user a Telegram approval message — a
harassment/spam vector), unlimited file-upload attempts (50 MB
`client_max_size` per request, `create_api_server`).

Fix (v4, planned): per-IP + per-account rate limits on the backend for
`/api/auth/*` (e.g. 5 attempts / 15 min per identifier, then temporary
block), on file upload (per-user daily quota), and on admin endpoints.
Log rate-limit hits to `audit_log`.

### A-03 — Login sessions and 6-digit codes never expire server-side (High)

Evidence: `auth_sessions` has `created_at DEFAULT CURRENT_TIMESTAMP`,
but `api_auth_verify_code` (`kism.bot`, ~line 1209) matches only
`session_id + code + status='pending'` — no age check — and
`api_auth_status` returns the token for any `approved` session
regardless of age. The error message says "الرمز غير صحيح أو منتهي
الصلاحية" ("wrong or expired"), but no expiry is enforced in the code
I read. There is also no attempt counter / lockout on code guesses
(`grep attempt|tries|lockout` over `kism.bot`: nothing).

Impact: a 6-digit code has 10^6 possibilities; with no expiry and no
attempt limit, an attacker who learns a `session_id` (e.g. from logs,
a shared screenshot, or a leaked URL) can brute-force the code
indefinitely. The `session_id` itself is `secrets.token_hex(12)`
(96 bits — not guessable), so exploitation needs the `session_id` to
leak first; the missing expiry still turns a short-lived login into a
permanent one.

Fix (v4): enforce a 10-minute TTL on `pending` sessions and codes in
the backend (reject + delete expired rows), count failed code attempts
per session (lock the session after 5 failures), and expire issued
tokens (or bind them to a Firebase session). The `SYSTEM_ARCHITECTURE.md`
§4.1 note records the 10-minute TTL as a v4 requirement — confirm the
backend track implements it.

### A-04 — `ADMIN_IDS` and Firestore/backend `role='admin'` are two separate admin lists (Medium)

Evidence: bot-side admin checks use `ADMIN_IDS` (env, comma-separated
Telegram IDs, default `123456789` — a placeholder that must never be a
real admin); Firestore/backend admin checks use `users.role == 'admin'`.
Nothing synchronises them.

Impact: revoking admin in one place leaves it in the other. A person
removed as admin in Firestore can still run bot admin commands, and
vice versa.

Fix (v4): single source of admin truth — the backend's `users.role`.
The bot should ask the backend "is this Telegram ID an admin?" instead
of consulting its own env list; keep `ADMIN_IDS` only as a bootstrap
list for the very first admin, documented as such.

### A-05 — Anonymous Firebase Auth can read broad collections (Medium)

Evidence: `kism_app/firebase/firestore.rules` (v3.1) allows
`allow read: if request.auth != null` on `identities`, `streams`,
`classFiles`, `announcements`, `teachers`, `config` — and anonymous
auth is enabled, so "authenticated" includes anonymous users who never
proved an identity. `isAdmin()` does a `get()` on the caller's `users`
doc; if that doc does not exist the lookup fails closed (deny), which
is correct — but every read rule that only checks `request.auth != null`
grants anonymous users the whole collection.

Impact: low-sensitivity data (announcements, teacher directory,
streams) is readable by anyone who can create an anonymous session —
i.e. anyone. That may be acceptable for announcements, but it is not
acceptable for `identities` (Telegram ↔ Firebase linkage) or `config`.

Fix (v4): rewritten rules must distinguish anonymous from identified
users (e.g. require a `users` doc with `status == 'ok'`, or a
non-anonymous provider) for anything beyond public announcements;
`identities` reads must be owner-or-admin only. The sibling rules track
owns this — re-verify against the rewritten file before deploy.

### A-06 — Session tokens stored in plaintext; no revocation list (Medium)

Evidence: `auth_sessions.token` is stored as-is in SQLite and returned
verbatim by `api_auth_status`; `auth_user` accepts any `approved`
token with no expiry or revocation check. The token itself is
`secrets.token_urlsafe(32)` (good entropy — not a finding).

Impact: anyone who reads the database file (or a backup, or a Render
disk snapshot) owns every live session. There is no way to revoke one
session without wiping the table.

Fix (v4): store only a hash of the token (e.g. SHA-256) in Postgres,
compare hashes on lookup; add a `revoked_at` / expiry column; add a
logout endpoint that revokes the caller's token. At minimum, document
that a database leak = a session leak and rotate after any incident.

### A-07 — File uploads: 50 MB, no per-user quota, no type validation observed (Medium)

Evidence: `create_api_server(..., client_max_size=50 * 1024 * 1024)`;
no file-type or per-user quota check was found in the upload path I
read (`api_upload_file`).

Impact: storage-channel abuse (a user filling the Telegram channel),
and potentially malicious files being redistributed to students via
the file library (the app renders/downloads them).

Fix (v4): backend-side allow-list of file types, per-user upload quota
(count + bytes/day), and a scan/quarantine step if the backend track
provides one. At minimum, log every upload (uploader, size, type) to
`audit_log`.

### A-08 — `BOT_TOKEN` handling (Low — verify, do not assume)

Evidence: `kism.bot` line ~123 reads `BOT_TOKEN` via `os.getenv`
(verified: the line contains `os.getenv`). The fallback value on that
line was redacted in my tool output, so I **could not verify** whether
the fallback is an empty string, a placeholder, or a real token. I do
not claim a hardcoded token exists.

Action: the coordinator (or anyone with the file open) should confirm
the fallback is empty/placeholder, and if a real token is present,
rotate it via @BotFather immediately and set it only via env/Render
secret. The bot must fail loudly at startup when `BOT_TOKEN` is unset
rather than starting in a broken state.

### A-09 — Firebase client config placeholders are committed (Low — no action)

Evidence: `kism_app/lib/config/firebase_options.dart` contains
`PASTE_YOUR_*` placeholders and `isConfigured` returns false until
real values are injected by CI. These are not secrets (Firebase web
config is public by design) and the placeholder pattern is correct.
No action; recorded so a scanner flagging the file is understood.

### A-10 — No integrity check on the sync path (Medium, v4 planned)

The outbox → Firestore mirror has no checksum or reconciliation job in
the design I was given. A bug that writes a wrong document, or a
`dead` row that is reset without fixing the cause, can leave the
read-model wrong with nothing noticing.

Fix: a periodic reconciliation job (compare Postgres row counts /
sampled hashes against Firestore per collection) and an alert on any
`dead` outbox row. Recorded as open design question #4 in
`SYSTEM_ARCHITECTURE.md` §8.

## 4. Residual risks (accepted / to be managed, not fixed in this track)

| # | Risk | Why it remains | Owner / mitigation |
|---|---|---|---|
| R-01 | Signing secrets wrong (CI run #19) | Only the user holds the keystore backup v2 | User re-sets 4 secrets (§10 of `DEPLOYMENT_GUIDE.md`); until then no trustworthy release APK |
| R-02 | Render free tier: no persistent disk, free Postgres expires, services sleep | Cost choice, not a bug | Paid Postgres + backups before production data; see `DEPLOYMENT_GUIDE.md` §2.2 |
| R-03 | No live verification here: CI, Postgres, Render, Firebase emulator, device test all unrun in this worktree | No access from this environment | Phase 16 checklist (`DEPLOYMENT_GUIDE.md` §9) — every item marked unverified until run |
| R-04 | Bot degraded-mode queue loss on restart | Free tier has no disk; local SQLite fallback is not durable on Render | Degraded mode is notify/read-only on Render; full fallback only on a local machine with a real disk |
| R-05 | No alerting on outbox backlog / `dead` rows | No monitoring wired up in v4 design | Operator checks outbox counts after deploy; add alerting as a follow-up |
| R-06 | Single service-account JSON with broad Firestore access, shared by 3 services | Simplicity of v4 | Scope per-service accounts later; rotate immediately if ever exposed |
| R-07 | Telegram storage channel as file store | Design choice from v3.1 (kept) | Files are metadata-only in Postgres; channel compromise = file leak. Keep the channel private, never publish its invite |
| R-08 | `ADMIN_IDS` default `123456789` | Placeholder in code | Never deploy with the default; always set the env var (A-04 covers the deeper fix) |
| R-09 | **Service token grants admin scope.** `BACKEND_SERVICE_TOKEN` authenticates the bot's mirror writes as a service principal with the `admin` role (by design — the bot must upsert users, mirror grades/files/announcements and upsert channels). Anyone holding the token can call any admin endpoint (approve/ban users, change roles, delete content). There is no per-endpoint scoping, no expiry and no revocation list — rotation means changing the value on both Render services and restarting them. The `teacher_telegram_id` assertion on grades/announcements is covered by the same trust boundary: only the service principal may assert a teacher, and a token holder could already act as any admin. | Token is a bearer credential with no expiry | Long random value (`secrets.token_urlsafe(48)`), set only in Render dashboard env vars on `kism-backend` + `kism-bot` (never in git, never in the app); rotate on any suspected exposure and after any team change; consider per-endpoint service scopes + short-lived tokens as a follow-up hardening step |

## 5. What was verified clean (in this inspection)

- Parameterised SQL throughout the bot (`?` placeholders; no string
  interpolation into queries observed in the paths I read).
- Session IDs (`token_hex(12)`) and approval tokens
  (`token_urlsafe(32)`) use `secrets`, not `random`.
- Firebase ID-token verification uses the Admin SDK's
  `verify_id_token` (not a hand-rolled JWT check), and failure degrades
  to Telegram-only mode without crashing startup.
- `keystore` / `key.properties` are git-ignored (`kism_app/.gitignore`,
  verified); no secret file is tracked in this branch (`git ls-files`
  check — see `DEPLOYMENT_GUIDE.md` §9, item 17).
- `isAdmin()` failing closed when the caller's `users` doc is missing
  (rules `get()` on a missing doc denies rather than grants).
- No `audit_log` absence is itself a finding (F-04), not a clean bill —
  listed here only to be precise about what "clean" means.

## 6. Pre-deploy security checklist (all must be true)

- [ ] A-01: backend CORS allow-list set; bot `*` removed.
- [ ] A-02: rate limits on `/api/auth/*` + uploads, with logging.
- [ ] A-03: 10-minute session/code TTL + 5-attempt lockout enforced and tested.
- [ ] A-04: single admin source of truth (backend `users.role`).
- [ ] A-05: rewritten Firestore rules re-verified (anonymous reads restricted; `identities` owner/admin only).
- [ ] A-06: tokens stored hashed; logout/revocation exists.
- [ ] A-08: `BOT_TOKEN` fallback confirmed empty/placeholder (rotate if not).
- [ ] Signing secrets re-set (R-01); service-account JSON set only in Render, never in git.
- [ ] `BACKEND_SERVICE_TOKEN` set to the same long random value on `kism-backend` and `kism-bot` (never in git, never in the app); rotate on any exposure (R-09).
- [ ] `render.yaml` env vars all set in the dashboard; `DATABASE_URL` untouched by hand.
- [ ] CI leak-guard green on the merged `main`.

## 7. Findings from the full audit (to be merged by coordinator)

> **This section is intentionally left for the coordinator.** A sibling
> audit track is producing `AUDIT.md` in parallel. Its findings are not
> in this file and were not available when this audit was written. The
> coordinator should merge that track's findings here, under the same
> severity scale (§1), and:
>
> - mark any finding that duplicates one above as "duplicate of A-xx /
>   F-xx" rather than listing it twice;
> - add any new finding with its own ID (A-11, A-12, …), evidence (file
>   + line), and fix/owner;
> - update the pre-deploy checklist (§6) and the residual-risk table
>   (§4) if the merged findings add blockers;
> - re-run the Phase 16 checklist (`DEPLOYMENT_GUIDE.md` §9) if a
>   merged finding changes a pass/unverified verdict.
>
> Until that merge happens, this file is **my own inspection only** —
> it is not the full audit.
