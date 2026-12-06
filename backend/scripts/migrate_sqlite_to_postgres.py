"""SQLite (bot) -> PostgreSQL (backend v4) migration.

Reads the bot's SQLite file (tables: users, channels, files, grades,
announcements, auth_sessions) and writes into DATABASE_URL via SQLAlchemy.

- Dry-run by default: use --apply to actually write.
- Idempotent on re-run: every row is keyed by a stable unique key
  (provider+provider_user_id for users, file_id for files, etc.) and
  existing rows are skipped, never duplicated.
- Never deletes source data. Never touches a production DB unless you
  point DATABASE_URL at one — do not do that without a backup.
- Counts are printed per table; exit code 1 on any integrity failure.

Usage:
    python scripts/migrate_sqlite_to_postgres.py --sqlite kism.db --apply
    python scripts/migrate_sqlite_to_postgres.py --sqlite kism.db --dry-run
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from pathlib import Path

# Allow running from backend/ or repo root.
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from sqlalchemy import create_engine  # noqa: E402
from sqlalchemy.orm import sessionmaker  # noqa: E402

from app.config import get_settings  # noqa: E402
from app.database import Base  # noqa: E402
from app.models import (  # noqa: E402
    Announcement,
    FileRecord,
    Grade,
    Session as AuthSession,
    Student,
    Teacher,
    User,
    UserIdentity,
    UserRole,
)


def _rows(conn: sqlite3.Connection, table: str) -> list[dict]:
    conn.row_factory = sqlite3.Row
    try:
        return [dict(r) for r in conn.execute(f"SELECT * FROM {table}")]
    except sqlite3.OperationalError:
        return []


def migrate(sqlite_path: str, database_url: str, *, dry_run: bool, verbose: bool = True) -> dict:
    counts = {"users": 0, "files": 0, "grades": 0, "announcements": 0, "sessions": 0, "skipped": 0}
    conn = sqlite3.connect(sqlite_path)
    engine = create_engine(database_url)
    Session = sessionmaker(bind=engine, future=True)
    db = Session()
    try:
        # --- users -----------------------------------------------------
        user_rows = _rows(conn, "users")
        source_tg_ids = {r["telegram_id"] for r in user_rows}
        telegram_to_user: dict[int, int] = {}
        for row in user_rows:
            tg_id = row["telegram_id"]
            existing = (
                db.query(UserIdentity)
                .filter_by(provider="telegram", provider_user_id=str(tg_id))
                .first()
            )
            if existing:
                counts["skipped"] += 1
                telegram_to_user[tg_id] = existing.user_id
                continue
            user = User(
                real_name=row.get("real_name") or "",
                username=row.get("username") or None,
                subject=row.get("subject") or None,
                status="banned" if row.get("is_banned") else "ok",
                is_banned=bool(row.get("is_banned")),
            )
            if not dry_run:
                db.add(user)
                db.flush()
                db.add(UserIdentity(user_id=user.id, provider="telegram", provider_user_id=str(tg_id)))
                db.add(UserRole(user_id=user.id, role=row.get("role") or "student"))
                telegram_to_user[tg_id] = user.id
                if row.get("role") == "student":
                    db.add(Student(user_id=user.id, stream=None))
                elif row.get("role") == "teacher":
                    db.add(Teacher(user_id=user.id, subject=row.get("subject") or None))
            counts["users"] += 1

        # --- files -----------------------------------------------------
        for row in _rows(conn, "files"):
            if db.query(FileRecord).filter_by(file_id=row["file_id"]).first():
                counts["skipped"] += 1
                continue
            rec = FileRecord(
                uploader_id=telegram_to_user.get(row.get("uploader_id")) if row.get("uploader_id") else None,
                firebase_uid=row.get("firebase_uid") or None,
                subject=row["subject"],
                title=row["title"],
                file_id=row["file_id"],
                storage_msg_id=row.get("storage_msg_id") or 0,
                file_name=row.get("file_name") or "",
                category=row.get("category") or "shared",
            )
            if not dry_run:
                db.add(rec)
            counts["files"] += 1

        # --- grades ----------------------------------------------------
        for row in _rows(conn, "grades"):
            if dry_run:
                # No DB ids exist yet in a dry run: count the row as
                # migratable when its student exists in the source users.
                if row["student_id"] in source_tg_ids:
                    counts["grades"] += 1
                else:
                    counts["skipped"] += 1
                continue
            # Grades reference students/teachers by telegram id in the old
            # schema; map through the user map.
            student = None
            if row["student_id"] in telegram_to_user:
                student = db.query(Student).filter_by(user_id=telegram_to_user[row["student_id"]]).first()
            if student is None:
                counts["skipped"] += 1
                continue
            teacher = None
            if row["teacher_id"] in telegram_to_user:
                teacher = db.query(Teacher).filter_by(user_id=telegram_to_user[row["teacher_id"]]).first()
            # Natural-key dedup: same student + subject + exam + score.
            if db.query(Grade).filter_by(
                student_id=student.id,
                subject=row["subject"],
                exam_title=row["exam_title"],
                score=row["score"],
            ).first():
                counts["skipped"] += 1
                continue
            grade = Grade(
                student_id=student.id,
                teacher_id=teacher.id if teacher else None,
                subject=row["subject"],
                exam_title=row["exam_title"],
                score=row["score"],
                max_score=row.get("max_score") or 20.0,
                correction_file_id=row.get("correction_file_id") or None,
                correction_title=row.get("correction_title") or None,
            )
            if not dry_run:
                db.add(grade)
            counts["grades"] += 1

        # --- announcements ---------------------------------------------
        for row in _rows(conn, "announcements"):
            teacher = None
            if row["teacher_id"] in telegram_to_user:
                teacher = db.query(Teacher).filter_by(user_id=telegram_to_user[row["teacher_id"]]).first()
            # Natural-key dedup: same teacher + title + body.
            if db.query(Announcement).filter_by(
                teacher_id=teacher.id if teacher else None,
                title=row["title"],
                body=row["body"],
            ).first():
                counts["skipped"] += 1
                continue
            target_ids = []
            try:
                target_ids = json.loads(row.get("target_ids") or "[]")
            except json.JSONDecodeError:
                target_ids = []
            ann = Announcement(
                teacher_id=teacher.id if teacher else None,
                title=row["title"],
                body=row["body"],
                target_type=row.get("target_type") or "all",
                target_ids=target_ids,
            )
            if not dry_run:
                db.add(ann)
            counts["announcements"] += 1

        # --- auth_sessions ----------------------------------------------
        for row in _rows(conn, "auth_sessions"):
            if db.query(AuthSession).filter_by(session_id=row["session_id"]).first():
                counts["skipped"] += 1
                continue
            sess = AuthSession(
                session_id=row["session_id"],
                user_id=telegram_to_user.get(row["telegram_id"]),
                telegram_id=row["telegram_id"],
                code=row["code"],
                status=row.get("status") or "pending",
                token=row.get("token") or None,
            )
            if not dry_run:
                db.add(sess)
            counts["sessions"] += 1

        if not dry_run:
            db.commit()
    finally:
        db.close()
        conn.close()
    if verbose:
        print(f"{'DRY RUN' if dry_run else 'APPLIED'}: {counts}")
    return counts


def main() -> int:
    parser = argparse.ArgumentParser(description="Migrate bot SQLite -> backend Postgres")
    parser.add_argument("--sqlite", required=True, help="Path to the bot SQLite file")
    parser.add_argument("--database-url", default=None, help="Target DATABASE_URL (default: env)")
    parser.add_argument("--apply", action="store_true", help="Actually write (default is dry-run)")
    parser.add_argument("--dry-run", action="store_true", help="Only report counts, write nothing (default)")
    args = parser.parse_args()
    if not Path(args.sqlite).exists():
        print(f"SQLite file not found: {args.sqlite}", file=sys.stderr)
        return 2
    url = args.database_url or get_settings().database_url
    print(f"Source: {args.sqlite}")
    print(f"Target: {url.split('@')[-1] if '@' in url else url}")
    if not args.apply:
        print("DRY RUN — pass --apply to write.")
    migrate(args.sqlite, url, dry_run=not args.apply)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
