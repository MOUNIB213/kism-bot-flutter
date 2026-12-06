# SQLite → PostgreSQL Migration Plan (bot → backend v4)

Source: the bot's SQLite file (`kism.db` on Render today — **Render free
has no persistent disk, so the live file is lost on redeploy; migrate
from the most recent backup you have**). Tables: `users`, `channels`,
`files`, `grades`, `announcements`, `auth_sessions`.

Target: PostgreSQL via `DATABASE_URL`, schema from
`backend/alembic/versions/0001_initial.py`.

## 1. Backup

1. Copy the SQLite file: `cp kism.db kism.db.bak.YYYYMMDD`.
2. Snapshot the target Postgres (`pg_dump`) before any write.
3. Keep both until cutover is verified. Never delete source data as
   part of this migration.

## 2. Schema creation

```bash
cd backend
DATABASE_URL=postgresql://… alembic upgrade head
```

Verify: 19 tables exist (`users`, `user_identities`, `user_roles`,
`students`, `teachers`, `classes`, `subjects`, `grades`, `lessons`,
`announcements`, `files`, `conversations`, `conversation_participants`,
`messages`, `notifications`, `sessions`, `audit_logs`,
`outbox_events`, `sync_status`).

## 3. Data migration mapping

Run the script (dry-run first):

```bash
python scripts/migrate_sqlite_to_postgres.py --sqlite kism.db --dry-run
python scripts/migrate_sqlite_to_postgres.py --sqlite kism.db --apply
```

| Source table | Target | Mapping notes |
| --- | --- | --- |
| `users` | `users` + `user_identities` + `user_roles` + `students`/`teachers` | `telegram_id` → identity `(telegram, <id>)`; `role` → `user_roles` row; `role=student` creates a `students` row, `teacher` creates a `teachers` row; `is_banned=1` → `status=banned` |
| `channels` | — (not migrated) | Channel config lives in bot env, not the backend |
| `files` | `files` | `uploader_id` mapped via the user map; `firebase_uid` preserved; `file_id` is the dedup key |
| `grades` | `grades` | `student_id`/`teacher_id` (Telegram ids) mapped to new `students`/`teachers` rows; rows whose student is missing are skipped and counted |
| `announcements` | `announcements` | `target_ids` JSON parsed; unparseable JSON → `[]` |
| `auth_sessions` | `sessions` | `session_id` is the dedup key; pending codes are migrated as-is (they expire by `expires_at` if set) |

## 4. Idempotency / duplicate detection

- Users deduped by `(provider, provider_user_id)`.
- Files deduped by `file_id`; sessions by `session_id`.
- Grades deduped by natural key (student + subject + exam_title + score);
  announcements by (teacher + title + body).
- Re-running the script skips already-migrated rows and reports them
  under `skipped`. It never inserts duplicates and never deletes.
- Grades with no matching student are skipped (counted) — investigate
  those Telegram ids before cutover.

## 5. Validation

After `--apply`, check:

```sql
-- record counts match the source (minus skipped rows, which are listed)
SELECT (SELECT COUNT(*) FROM users) AS users,
       (SELECT COUNT(*) FROM files) AS files,
       (SELECT COUNT(*) FROM grades) AS grades,
       (SELECT COUNT(*) FROM announcements) AS announcements;
```

- Every `users` row has exactly one `user_identities` row.
- Every `students`/`teachers` row points at an existing `users` row.
- No `grades.student_id` is NULL.
- Spot-check 5–10 rows per table against the SQLite source.
- Run the backend test suite and smoke-test `/health`, `/auth/telegram`,
  and one grade read against the migrated DB.

## 6. Safe cutover

1. Put the bot in read-only/maintenance mode (stop writes).
2. Take a final SQLite backup; run the migration once more (idempotent —
   only new rows are added).
3. Point the backend at Postgres; start the API + worker.
4. Verify `/admin/sync-status` shows events flowing to Firestore.
5. Switch the Flutter app's `BACKEND_URL` to the new backend.
6. Keep the bot's SQLite file archived for 30 days before deleting.

## 7. Rollback plan

- **Before cutover:** restore Postgres from the `pg_dump` snapshot;
  the bot keeps running against SQLite unchanged.
- **After cutover:** stop the backend/worker, restore Postgres from the
  snapshot, re-point the app at the old setup. Outbox events created
  after the snapshot are lost — re-run the migration from the SQLite
  backup if needed.
- `alembic downgrade` drops the v4 tables: only use it on a disposable
  database, never as the rollback mechanism for production data.
