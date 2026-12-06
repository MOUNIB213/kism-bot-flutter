# AUDIT — KISM Ecosystem v3.1.0 → v4 (Phase 1, Track 1)

- **Base commit:** `2cfe4a8` — "3AM3 v3.1.0 — bot-independent: Firestore data, aqua design, file notifications"
- **Branch:** `ecosystem-v4-audit`
- **Scope:** whole tree as committed — `kism.bot` (1,614 lines), `kism_app/lib` (9,946 lines: 8 screens, 5 services, theme, widgets, config), `kism_app/firebase/firestore.rules` (159 lines), `render.yaml`, `requirements.txt`, `.github/workflows/build-apk.yml`, `kism_app/android/*gradle*`, `kism_app/test` (11 files, 125 tests).
- **Method:** full read of every source file + static verification (see § Verification). No code was changed. Firestore rules findings are static analysis — no Firebase emulator/CLI was available in this sandbox, so rules were **not** executed against an emulator; the dangerous ones (C1, H4, H5, H6) follow directly from the rule text plus the client code that hits them and should be confirmed with the emulator before v4 ships.
- **Date:** 2026-12-05

## Summary

| Severity | Count |
|---|---|
| Critical | 1 |
| High | 8 |
| Medium | 17 |
| Low | 14 |
| **Total** | **40** |

The single most urgent item is **C1**: any authenticated user can grant themself the `admin` role in Firestore at account-creation time, because the `users` create rule constrains only `status` and `isAdmin()` trusts the role field of that same self-written document. Everything else in the rules (streams, config, grades, user management) keys off `isAdmin()`, so C1 collapses the whole Firestore authorization model.

The second theme is **rules-vs-client drift**: three separate client flows write documents in ways the committed rules forbid (H4 chat updates, H5 Telegram profile creation, H6 teacher user-list query). Each fails silently (errors swallowed by `catch (_) {}` / `onError: (_) {}`), so the app degrades quietly instead of loudly.

The third theme is the **Telegram bot's missing server-side authorization**: privileged bot callbacks are gated only by which menu buttons a user was once shown (H2), and bans are enforced only at `/start` (H3). The REST API, by contrast, checks roles correctly on nearly every endpoint — the bot side simply never got the same treatment.

The fourth theme is the **file pipe's fragile auth**: Firebase ID-token verification depends on a service-account env var that `render.yaml` does not declare (H7), and Firebase-token callers crash most API endpoints with `KeyError` → HTTP 500 (H8).

What is **not** broken (verified by reading): `flutter analyze` is clean (0 errors, 0 warnings); all 125 Flutter tests pass; the REST API admin endpoints do check `role == 'admin'`; Firestore `grades` create correctly requires `teacherUid == uid` plus a teacher/admin role; `messages` updates are restricted to `readBy`; `fileNotifications` delete is denied; no secrets are committed (`firebase_options.dart` is placeholders, CI injects config from secrets).

---

## Critical

### C1 — Self-granted admin: `users` create rule does not constrain `role`, and `isAdmin()` trusts that field
- **Files:** `kism_app/firebase/firestore.rules:26-29` (create rule) + `:11-14` (`isAdmin()`)
- **What:** `allow create` requires only `request.auth.uid == uid` and `request.resource.data.status == 'pending'` — there is no constraint on `role`. `isAdmin()` returns true whenever the caller's own `users` document has `role == 'admin'`. So any authenticated user (including an anonymous one) can create `users/{ownUid}` with `{role: 'admin', status: 'pending'}` and instantly become admin. The admin-only update rule (`:35`, `allow update: if isAdmin()` with no field restrictions) then lets them flip their own `status` to `'ok'` and rewrite any user document.
- **Why it matters:** Full Firestore takeover: write `streams`/`config`, delete any grade/announcement, approve/ban/promote any user, read all `fileNotifications`. The email-register UI only offers student/teacher (`login_screen.dart`), but `FirebaseAuthService.register()` writes whatever `role` string the caller passes (`firebase_auth_service.dart:250-270`), and nothing stops a direct SDK call.
- **Fix:** Add `request.resource.data.role in ['student', 'teacher']` (and validate `status`/`email` types) to the create rule; better, derive admin from a server-managed source (custom claims or a separate `admins/{uid}` collection written only by a Cloud Function).

---

## High

### H1 — 6-digit Telegram login code has no expiry, no attempt limit, no lockout
- **Files:** `kism.bot:1209-1225` (`api_auth_verify_code`), `kism.bot:1161-1193` (`api_auth_request`)
- **What:** Codes are stored in `auth_sessions` with `status='pending'` and verified by exact match only. `created_at` is never checked, there is no attempt counter, no lockout, no rate limit on the endpoint. `session_id` is returned to whoever calls `/api/auth/request` with a known username/Telegram ID, so an attacker can mint a session for a victim and brute-force the 1,000,000-code space offline-style against the endpoint.
- **Why it matters:** Account takeover of any Telegram-login user without touching their Telegram account; the victim's only defence is noticing an unexpected login-approval DM.
- **Fix:** Expire codes after 10 minutes, invalidate the session after 5 failed attempts, rate-limit `/api/auth/request` and `/api/auth/verify-code` per identifier/IP.

### H2 — Bot admin/teacher callbacks have no server-side role check; stale buttons stay live after demotion/ban
- **Files:** `kism.bot:969-1107` (`cb_admin_stats`, `cb_admin_users`, `cb_admin_user_detail`, `cb_adm_mk_teacher`, `cb_adm_mk_student`, `cb_adm_ban`, `cb_admin_channels`, `cb_admin_ch_edit`, `msg_admin_ch_save`, `cb_admin_broadcast`, `msg_admin_broadcast`), `kism.bot:769-854` (`cb_teacher_add_grade`, `cb_teacher_announce` + grade/announce FSM chain). Only `cb_admin_panel:959-965` checks `u["role"] != "admin"`.
- **What:** Privilege is enforced only when the menu is built (`main_menu_kb(role)`). Handlers never re-check the caller's current role or ban status. Telegram inline keyboards persist in message history indefinitely, so a demoted admin/teacher — or a banned user — keeps every privileged button they ever received, and the bot executes it. (Verified by scanning every handler: the only role enforcement in the whole bot is `cb_admin_panel` and the `/start` ban check.)
- **Why it matters:** Demotion and banning do not revoke anything in practice. A banned user with an old menu can still upload files, message teachers, add grades, broadcast, change channels, and promote/ban other users.
- **Fix:** Re-check `role` (and `is_banned`) from the DB at the top of every privileged handler; consider also invalidating old keyboards by editing them on demotion/ban.

### H3 — Banned users keep full API access: tokens never expire and `auth_user` never checks `is_banned`
- **Files:** `kism.bot:1126-1159` (`auth_user`), `kism.bot:458` (ban checked only in `cmd_start`), `kism.bot:1166` (checked only in `api_auth_request`)
- **What:** `auth_user` resolves a bearer token to a user and returns it without checking `is_banned`. Tokens in `auth_sessions` have no expiry and no revocation path. A user banned after logging in keeps using every REST endpoint (and, per H2, every bot callback) indefinitely.
- **Why it matters:** The ban feature is effectively cosmetic after first login.
- **Fix:** Check `is_banned` in `auth_user` (401/403 for banned users); add token expiry + rotation and a logout/revoke endpoint.

### H4 — No `update` rule on `/chats/{chatId}`, but the client updates the chat doc on every send and every re-open
- **Files:** `kism_app/firebase/firestore.rules:68-75` (only `read` + `create` on `chats`); `kism_app/lib/services/firestore_data_service.dart:594-612` (`sendMessage` merge-sets `lastMessage`/`updatedAt` after adding the message), `:511-556` and `:466-505` (`getOrCreateChatWithUid` / `getOrCreateChatWithTeacher` merge-set `participantNames` when the chat already exists)
- **What:** Every message send writes the message successfully, then the chat-doc update is denied by the rules and the exception propagates — the UI shows an error snackbar for a message that was actually sent, and `lastMessage`/`updatedAt` never update (chat list ordering and last-message preview go stale). Worse, re-opening an existing chat hits the same denied merge-set and throws before the chat screen opens at all.
- **Why it matters:** Core chat flow is broken on second use; users see spurious errors for successful sends.
- **Fix:** Add `allow update: if request.auth != null && request.auth.uid in resource.data.participantUids && request.resource.data.diff(resource.data).affectedKeys().hasOnly(['lastMessage', 'lastMessageAt', 'updatedAt', 'participantNames'])`.

### H5 — Telegram users can never get a Firestore profile: `ensureTelegramUserProfile` writes `status: 'ok'`, but the create rule demands `'pending'`
- **Files:** `kism_app/lib/services/firestore_data_service.dart:325-355` (writes `status: 'ok'`); `kism_app/firebase/firestore.rules:26-29` (create requires `status == 'pending'`); owner update rule `:31-34` forbids touching `status`/`role`; `kism_app/lib/screens/dashboard_screens.dart:165-180` (call site swallows the error with `catch (_) {}`)
- **What:** The one-time Telegram self-migration always fails with permission-denied, silently. Consequences: `currentUserProfile()` returns null, `_loadAll` (`dashboard_screens.dart:241-270`) subscribes to no role streams, and the home shows an empty student UI (name "3AM3", no grades/announcements/teachers). `updateOwnProfileFields` (`firestore_data_service.dart:210-235`) has the same defect in reverse: a merge-set create on a missing doc carries no `status` field, so it is also denied. The mandatory-real-name dialog and profile saves therefore also fail for Telegram users.
- **Why it matters:** Telegram login — the primary login path — yields a broken, empty app. Email/Google users are unaffected (their register path writes `status: 'pending'`, which the rule allows).
- **Fix:** Allow create with `status == 'ok'` when `provider == 'telegram'` and `role` is constrained (see C1), or create the document via a Cloud Function; surface the error instead of swallowing it.

### H6 — Teachers' student list query is rejected wholesale: `watchAdminUsers` is unfiltered, but rules let teachers read only student docs
- **Files:** `kism_app/lib/services/firestore_data_service.dart:361-372` (`collection('users').snapshots()` with no filter); `kism_app/lib/screens/dashboard_screens.dart:214-230` (subscribed for `role == 'teacher'` too); `kism_app/firebase/firestore.rules:22-25` (teacher may read only docs with `role == 'student'`)
- **What:** Firestore rules are not filters — a query fails entirely if it could return any document the caller may not read. The unfiltered `users` query matches teacher/admin documents, so for a teacher the whole stream fails with permission-denied (swallowed by `onError: (_) {}`), `_students` stays empty, the teacher workspace shows "no students", and grade posting is impossible.
- **Why it matters:** The teacher's core workflow (post grades) is broken for every teacher.
- **Fix:** For teachers, query `users` with `.where('role', isEqualTo: 'student')`; keep the unfiltered list admin-only.

### H7 — File pipe depends on a service-account env var that `render.yaml` never declares, so on a fresh deploy every Firebase-token file call 401s — and the 401 wipes the Telegram session
- **Files:** `kism.bot:1126-1159` (`auth_user` only verifies Firebase tokens when `_FIREBASE_TOKEN_VERIFICATION` is true); `kism.bot:65-130` (`init_firebase_admin` needs `FIREBASE_SERVICE_ACCOUNT_JSON` or `FIREBASE_SERVICE_ACCOUNT_PATH`); `render.yaml:10-16` (declares only `BOT_TOKEN`, `ADMIN_IDS`, `PYTHON_VERSION`); `kism_app/lib/services/api_service.dart:48-62` (`buildFileHeaders` prefers the Firebase ID token whenever `FirebaseAuth.instance.currentUser` exists — including anonymous Telegram sessions); `kism_app/lib/services/api_service.dart:150-156` (`_decode` calls `clearSession()` on 401)
- **What:** Unless the service-account variable is set manually in the Render dashboard (nothing in the repo documents it — `README.md` only shows `BOT_TOKEN`/`ADMIN_IDS`/`WEB_PORT`), verification is disabled and the bot rejects every Firebase ID token with 401. The app then not only fails the file call, it deletes the user's saved Telegram token, logging them out.
- **Why it matters:** File list/upload/download — the v3.1 file pipe — is broken for all app users on a fresh deploy, with a destructive side effect.
- **Fix:** Declare the service-account variable in `render.yaml` (`sync: false`) and document setting it; do not clear the Telegram session on a file-pipe 401 (or fall back to the Telegram token when Firebase verification is unavailable).

### H8 — Firebase-token callers crash most API endpoints: the Firebase principal dict has no `role`/`telegram_id` keys, but handlers index them directly
- **Files:** `kism.bot:1126-1159` (`auth_user` returns `{'firebase_uid': uid, 'auth_kind': 'firebase'}`); crash sites: `api_onboarding_name:1231`, `api_grades:1247-1248`, `api_add_grade:1257,1285`, `api_send_correction:1326`, `api_download_correction:1340`, `api_send_file_to_me:1424`, `api_message_teacher:1470`, `api_announcements:1492-1493`, `api_create_announcement:1498-1503`, `api_admin_*:1513-1560` — all do `u["role"]` / `u["telegram_id"]` / `u["real_name"]` without `.get()`
- **What:** Any request authenticated with a Firebase ID token (the only token email/Google users have) raises an unhandled `KeyError` → HTTP 500 on every endpoint except `/api/files*` and `/api/health`. Only the file-pipe endpoints use `.get()` safely.
- **Why it matters:** The v3.1 app is "bot-independent" for data but still routes file calls through this API; any future or stray call with a Firebase token 500s instead of returning a clean 401/403.
- **Fix:** Normalize the Firebase principal to the same shape as a Telegram user (`role`, `telegram_id=None`, `real_name=None`) and return 403 where a Telegram identity is genuinely required.

---

## Medium

### M1 — `POST /api/grades/{id}/send-correction` has no ownership check (IDOR)
- **Files:** `kism.bot:1315-1328` (sends the correction to the caller with no check); compare `api_download_correction:1330-1350`, which correctly checks `student_id == caller or teacher/admin`
- **What:** Any authenticated user can have any grade's correction file DM'd to themself by guessing sequential grade ids.
- **Fix:** Apply the same ownership check as the download endpoint.

### M2 — Bot `corr_dl:` callback has no ownership check (IDOR)
- **Files:** `kism.bot:710-723` (`cb_corr_dl` fetches the grade by id and sends the file; grade ids are sequential integers)
- **What:** Any Telegram user who guesses a grade id receives that student's correction file. Buttons are only shown to the owner, but callback data is trivially enumerable.
- **Fix:** Check `g["student_id"] == call.from_user.id` (or teacher/admin) before sending.

### M3 — No score-range validation on the bot path; malformed grade input 500s the API
- **Files:** `kism.bot:801-812` (`msg_grade_score` accepts any float, e.g. -5 or 999); `kism.bot:1255-1290` (`api_add_grade`: `int(...)`/`float(...)` on untrusted multipart/JSON fields with no try/except; no check the student exists; missing fields silently default to `student_id=0`, `score=0.0`)
- **What:** Out-of-range scores are stored and displayed (the Firestore path validates 0–20, the bot path does not — inconsistent); malformed requests return 500 instead of 400.
- **Fix:** Validate `0 <= score <= 20` and student existence in both paths; validate/try-parse all inputs and return 400.

### M4 — `POST /api/teachers/{id}/message` lets any authenticated user make the bot DM any Telegram user
- **Files:** `kism.bot:1462-1472` (no check that `tid` is a teacher, no length limit; `u['real_name'] or u['telegram_id']` also KeyErrors for Firebase callers — see H8)
- **What:** The bot becomes an open relay for DMs to arbitrary Telegram ids, with the message attributed to the app user.
- **Fix:** Verify the target's role is `teacher` (and not banned), cap message length.

### M5 — Any authenticated user can list themself in the teachers directory
- **Files:** `kism_app/firebase/firestore.rules:127-130` (`teachers` create allows admin OR anyone whose `firebaseUid == request.auth.uid` — no role check); `:131-134` (update allows the same, without pinning `firebaseUid`)
- **What:** A student can create a `teachers` document with their own uid and arbitrary name/subject, appear in every student's "الأساتذة" tab, and receive in-app chats as a teacher. The update rule also lets them re-point `firebaseUid` afterward.
- **Fix:** Require the caller's `users` doc role to be `teacher` for self-create (or admin-only create), and forbid changing `firebaseUid` on update.

### M6 — `identities` collection is world-readable to authenticated users and writable by anyone claiming any Telegram id
- **Files:** `kism_app/firebase/firestore.rules:39-48` (`allow read: if request.auth != null` — includes anonymous users; create/update only requires `firebaseUid == request.auth.uid`, doc id is `tg_<telegramId>`)
- **What:** Anyone can read the full telegramId ↔ firebaseUid mapping, and anyone can overwrite `identities/tg_<victimTelegramId>` with their own uid. `getOrCreateChatWithTeacher` (`firestore_data_service.dart:466-505`) trusts that document, so students opening a chat with a teacher can be routed to the attacker instead. `registerIdentity` (`firebase_auth_service.dart:574-595`) does the same merge-write with no ownership proof.
- **Fix:** Restrict `identities` reads to owner/admin; only allow creating `tg_<id>` when the caller proves ownership of that Telegram id (e.g. a bot-issued linking token), or write identities only from the bot/server.

### M7 — Login-request endpoint is un-rate-limited, enumerable, and its approval DM carries no requester context
- **Files:** `kism.bot:1161-1193` (`api_auth_request` returns 404 vs 403 vs 200, distinguishing unknown/banned/known identifiers; sends an approval DM showing only time + code)
- **What:** An attacker can enumerate which usernames/IDs have accounts, spam a victim with login-approval DMs, and — if the victim taps approve on a request they did not initiate — the attacker's polling session receives the token. The victim cannot distinguish their own request from an attacker's.
- **Fix:** Rate-limit per identifier/IP, return a uniform response, and include requester context (IP / device / "if this wasn't you, tap reject") in the DM.

### M8 — SQLite lives on Render free ephemeral disk: every redeploy wipes all data; no WAL, no busy timeout
- **Files:** `kism.bot:181-260` (`init_db`, one connection per operation, default journal mode, default 5s busy timeout); `render.yaml:1-9` (`plan: free`, no disk); `kism.bot:139` (`DB_PATH` defaults to `kism_local.db` in the working directory)
- **What:** Render free has no persistent disk, so users, files, grades, announcements and auth sessions are lost on every redeploy/restart, with no backup and no migration path. Concurrent bot polling + API writes can also hit `SQLITE_BUSY` (database is locked) under load.
- **Fix:** Move durable state to a persistent store (Postgres / Render persistent disk) with a backup job; enable WAL mode + `busy_timeout`; add a periodic SQLite backup until the migration lands.

### M9 — Auth sessions and tokens never expire; `auth_sessions` grows unbounded
- **Files:** `kism.bot:1195-1225` (`api_auth_status` / `api_auth_verify_code` never consult `created_at`); `kism.bot:206-214` (table has `created_at` but no TTL/cleanup anywhere)
- **What:** Pending sessions, approved tokens and 6-digit codes are valid forever; there is no purge job, so the table grows with every login request.
- **Fix:** Expire pending sessions after 10 minutes and tokens after a defined TTL with rotation; add a periodic purge.

### M10 — CORS `*` + user-editable server URL + cleartext traffic: bearer tokens can be sent to an arbitrary host over HTTP
- **Files:** `kism.bot:1109-1119` (`Access-Control-Allow-Origin: *`, `Authorization` allowed); `kism_app/lib/screens/login_screen.dart:690-700` (server URL is a free-text field, saved by `api_service.dart:91-104` with no validation); `kism_app/android/app/src/main/AndroidManifest.xml:5` (`android:usesCleartextTraffic="true"`); `README.md` even suggests `http://10.0.2.2:8080`
- **What:** A user tricked into entering an attacker-controlled (or plain-`http://`) server URL will send their Telegram session token to that host. Tokens are long-lived (M9), so the leak is durable.
- **Fix:** Accept only `https://` URLs (except loopback), remove `usesCleartextTraffic`, and consider an origin allowlist on the API.

### M11 — `classFiles` create has no field validation: forged library entries with arbitrary `botFileId`
- **Files:** `kism_app/firebase/firestore.rules:56-61` (only checks `uploaderUid == request.auth.uid`)
- **What:** Any authenticated user can create entries with arbitrary title/subject/category and any integer `botFileId` — including another file's id — which the file viewer will then download.
- **Fix:** Validate field types/presence in the rules; ideally have the server confirm the caller owns that `botFileId` (or accept as a known limitation, since downloads are open by design).

### M12 — `fileNotifications` create is un-rate-limited and `fromName` is client-supplied
- **Files:** `kism_app/firebase/firestore.rules:149-156` (create requires only `fromUid == request.auth.uid`); `kism_app/lib/services/file_notifications_service.dart:130-155` (fills `fromName` from the client-resolved display name)
- **What:** Any authenticated user can flood the admin inbox with requests/reports for nonexistent files, with a spoofed sender name (the rules never check `fromName` against the profile or that `fileId` exists).
- **Fix:** Throttle creation (client-side + a Cloud Function check), validate `fromName` server-side, and require the referenced file to exist.

### M13 — Client trusts the cached profile role first and never re-reads it
- **Files:** `kism_app/lib/services/firestore_content_service.dart:95-105` (`_roleOf` returns the cached email-profile role when present); same pattern in `firestore_data_service.dart:156-166`
- **What:** After an admin changes a user's role, the app keeps showing the old role (and old tabs) until restart/re-login. Writes are still denied by the rules, but the UI lies and admin streams fail noisily.
- **Fix:** Re-read the `users` document on each role check, or at least on app resume / after admin actions.

### M14 — `TextEditingController`s created inside `build()` wipe typed text on every stream update
- **Files:** `kism_app/lib/screens/dashboard_screens.dart:1355-1360` (teacher grade form: `examCtrl`, `scoreCtrl`), `:2085-2100` (admin channel form: four controllers)
- **What:** Every Firestore stream update triggers `setState` → rebuild → fresh controllers → whatever the teacher/admin was typing disappears.
- **Fix:** Hoist the controllers to `State` fields (init/dispose in the state class).

### M15 — Upload returns only `{"ok": true}`; the client matches the new file by title+subject, which races
- **Files:** `kism.bot:1370-1420` (`api_upload_file` returns no id); `kism_app/lib/services/firestore_data_service.dart:560-590` (`_findNewestBotFileId` picks the newest row with the same title+subject); `kism_app/lib/services/api_service.dart:290-300` (documents the workaround)
- **What:** Two users uploading different files with the same title+subject at the same time can each link the other's bot file id — including grade corrections, where the wrong PDF is then attached to a student's grade.
- **Fix:** Return the created file row/id from `POST /api/files` and use it directly.

### M16 — Telegram-only teachers can never be reached by in-app chat: `registerIdentity` is skipped for them
- **Files:** `kism_app/lib/main.dart:62-73` (explicit NOTE: identity registration skipped because the Telegram token is opaque); `kism_app/lib/services/firestore_data_service.dart:466-505` (`getOrCreateChatWithTeacher` throws `TeacherChatNotActivated` when no `identities/tg_<id>` exists)
- **What:** No `identities/tg_<id>` document is ever written for Telegram-login users, so students always get "الأستاذ لم يفعّل المحادثة داخل التطبيق بعد" for Telegram-only teachers. (Compounding H5: even the users-doc half of the migration fails.)
- **Fix:** Add a bot-mediated linking flow (the bot knows the Telegram id; the app needs a way to prove its anonymous Firebase uid to the bot) or have the bot write the identity itself.

### M17 — Bot list UIs cap at 25/20 students with no pagination
- **Files:** `kism.bot:772` (`students[:25]` in grade picker), `kism.bot:887` (`students[:20]` in announcement selector)
- **What:** In a class of more than 25 students, the rest are unreachable for grades and targeted announcements.
- **Fix:** Paginate or add a search/selection step.

---

## Low

### L1 — Unpinned dependencies make Render builds non-reproducible
- **Files:** `requirements.txt` (`aiogram>=3.25.0`, `aiosqlite>=0.20.0`, `aiohttp>=3.10.0`, `python-dotenv>=1.0.1`, `firebase-admin>=6.5.0`)
- **Fix:** Pin exact versions (`pip freeze` output) and update deliberately.

### L2 — `api_add_grade` multipart branch silently defaults missing fields to `student_id=0`, `score=0.0`
- **Files:** `kism.bot:1255-1290`
- **Fix:** Require `student_id`/`exam_title`/`score`; return 400 when absent.

### L3 — Grades list crashes on a non-numeric `score` (`(g['score'] as num)`)
- **Files:** `kism_app/lib/screens/dashboard_screens.dart:985-990`
- **Why:** Rules do not validate the `score` field type, so a malformed/malicious grade doc crashes the whole grades list.
- **Fix:** Parse defensively (`num.tryParse(...) ?? 0`) and validate `score` type in the rules.

### L4 — Telegram login polling has no timeout
- **Files:** `kism_app/lib/screens/login_screen.dart:130-160` (`Timer.periodic` every 2s until approved/rejected/cancelled)
- **Fix:** Stop after ~5 minutes with an "expired, try again" message.

### L5 — Anonymous Firebase sign-in failure is silent and breaks all Firestore reads
- **Files:** `kism_app/lib/services/firebase_auth_service.dart:560-573` (`ensureAnonymousAuth` returns false on any failure); `kism_app/lib/main.dart:62-73` and `dashboard_screens.dart:236` (fire-and-forget)
- **What:** If the Anonymous provider is disabled or the network fails, every Firestore read is permission-denied and every stream silently yields empty data.
- **Fix:** Surface a one-time error/snackbar when anonymous auth fails.

### L6 — Storage-source file download fetches an arbitrary URL with no timeout or validation
- **Files:** `kism_app/lib/screens/file_viewer_screen.dart:120-135` (`http.get(Uri.parse(url))`)
- **Why:** Combined with M11, a forged `classFiles` doc can make the app fetch any URL. The storage source is currently never produced by the app, so this is a latent path.
- **Fix:** Require `https`, validate/allowlist the host, add a timeout.

### L7 — Download path built from unsanitized server-controlled file name (path traversal)
- **Files:** `kism_app/lib/screens/file_viewer_screen.dart:430-460` (`'${dir.path}/$name'` where `name` comes from file metadata)
- **Fix:** Sanitize to basename, strip separators and `..`.

### L8 — Profile screen still falls back to the deprecated bot endpoint
- **Files:** `kism_app/lib/screens/profile_screen.dart:134-140` (`submitRealName` when `data == null`; production always passes `data`)
- **Fix:** Remove the fallback and the deprecated `submitRealName`/`getMe` API methods.

### L9 — `api_announcements` crashes on a malformed `target_ids` row
- **Files:** `kism.bot:1485-1495` (`json.loads(x["target_ids"] or "[]")` with no try/except)
- **Fix:** Guard the parse and skip malformed rows.

### L10 — CI silently falls back to the debug key and only analyzes `lib/`
- **Files:** `.github/workflows/build-apk.yml` (keystore step echoes a fallback message and continues; `flutter analyze --no-fatal-infos lib`); `kism_app/android/app/build.gradle.kts` (`lint { checkReleaseBuilds = false }` hides the `google_sign_in_android` lint crash instead of fixing it)
- **Fix:** Fail the release job loudly when signing secrets are absent; analyze the whole project; track the lint-crash upstream fix.

### L11 — `api_admin_user_role` accepts any role string and has no last-admin guard or audit log
- **Files:** `kism.bot:1532-1542` (UPDATE … with `body.get("role", "student")`)
- **Fix:** Whitelist roles, refuse demoting the last admin / self-demotion, log role changes.

### L12 — `unreadCount()` does a full `.get()` per chat on every message change (N+1 reads)
- **Files:** `kism_app/lib/services/firestore_data_service.dart:630-700`
- **Fix:** Keep an `unreadCount` counter on the chat doc, or limit the recount frequency.

### L13 — Email lockout is client-side and in-memory only
- **Files:** `kism_app/lib/screens/login_screen.dart:190-205` (5 attempts → 60s lock, reset on restart/reinstall)
- **Fix:** Rely on Firebase's server-side throttling and note the client lockout is cosmetic.

### L14 — `api_admin_channel` returns `ok` for unknown channel keys
- **Files:** `kism.bot:1555-1565` (UPDATE … WHERE key=? with no rowcount check)
- **Fix:** Return 404 when no row was updated.

---

## Verification (exact commands and outputs)

Run in the worktree `/tmp/kism-tracks/audit` on branch `ecosystem-v4-audit` (base `2cfe4a8`).

1. **Python syntax check** — `python3 -c "compile(open('kism.bot').read(), 'kism.bot', 'exec')"` →
   `PY_COMPILE OK` (Python 3.12.3). Note: this is syntax-only. `aiogram`/`aiosqlite`/`aiohttp`/`firebase-admin` are **not** installed locally, so the bot was **not** executed and no handler was run.
2. **Flutter version** — `~/sdks/flutter/bin/flutter --version` → `Flutter 3.50.1 • channel stable` (Dart 3.14.0).
3. **`flutter pub get`** (in `kism_app/`, `JAVA_HOME=/home/hatch/sdks/java17`) → `Got dependencies! 29 packages have newer versions incompatible with dependency constraints.` No changes to `pubspec.yaml`/`pubspec.lock` (`git status` clean afterwards).
4. **`flutter analyze --no-fatal-infos`** → exit 0, `29 issues found` — **all info-level, 0 errors, 0 warnings** (mostly `deprecated_member_use` for `package:flutter/material.dart` on Flutter 3.50.1 and `surfaceVariant`, plus two `prefer_const_*` infos and one `depend_on_referenced_packages` for `cross_file` in `test/firestore_data_service_test.dart:16`). Full output ends with `29 issues found. (ran in 14.5s)`.
5. **`flutter test`** — first full run (`flutter test 2>&1 | tail -15`) hung for >10 minutes with no output and was killed (SIGTERM). Re-run with `flutter test --reporter expanded` completed in ~25s: `00:25 +125: All tests passed!` (exit 0). Single-file check `flutter test test/api_service_test.dart` also passed 9/9. The earlier hang did not reproduce; it may have been first-run compilation plus output buffering, but it is recorded here honestly.
6. **Test count cross-check** — `grep -rh "test(\|testWidgets(" kism_app/test/*.dart | wc -l` → `125`, matching the claimed 125.
7. **Line counts** — `kism.bot` 1,614 lines; `kism_app/lib` 9,946 lines total (screens 5,311 incl. `dashboard_screens.dart` 2,225; services 2,909; widgets 1,202; theme 428; config 26; `main.dart` 134). Tracked files in the worktree: 68, matching the brief.
8. **Bot handler audit** — scripted scan of every `@router` handler for caller role/ban enforcement confirmed only `cb_admin_panel` checks `u["role"] != "admin"` and only `cmd_start` checks `is_banned` (H2/H3).
9. **`flutter build apk` was NOT attempted**, per the task constraints and the known sandbox Gradle-loopback block.

## Not verified / limitations

- **Firestore rules were not executed** (no `firebase` CLI / emulator, no Java on PATH for the emulator). Rules findings C1, H4, H5, H6, M5, M6, M11, M12 rest on the rule text + the client code that exercises them; confirm with `firebase emulators:exec` before v4 ships.
- **The bot was never run** (no dependencies installed, no `BOT_TOKEN` — and none was invented or requested). All `kism.bot` findings are from code reading plus the syntax check.
- **No live Render/Firebase state was checked** (no access from this track). H7 is conditional on the Render dashboard not having `FIREBASE_SERVICE_ACCOUNT_JSON` set; if it is set manually, H7's 401 scenario does not occur on the live service — but the repo as committed does not declare or document it, which is itself the defect.
- **No APK was built** (see above); Gradle/AGP/Kotlin versions (`settings.gradle.kts`: AGP 9.3.1, Kotlin 2.4.20, `flutter-plugin-loader` 1.0.0, Gradle 9.5.0) were read, not resolved. The CI #21 Maven Central 429 was transient and is not a code defect.
- **`DATABASE_GUIDE.md` was not present in this worktree** (as expected — local-only) and was not sought out.
