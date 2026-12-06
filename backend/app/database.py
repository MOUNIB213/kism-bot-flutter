"""Database engine / session management (SQLAlchemy 2.0).

DATABASE_URL is env-driven. Local dev and tests use SQLite; production is
expected to be PostgreSQL (Render Postgres). Pooling is tuned per dialect:
SQLite uses a NullPool-friendly single-connection setup (no pool_size on
SQLite), PostgreSQL uses a modest QueuePool. No live PostgreSQL was
available on this VM, so Postgres-specific behaviour is NOT integration
tested here — see backend/README.md.
"""

from __future__ import annotations

from sqlalchemy import create_engine
from sqlalchemy.orm import DeclarativeBase, sessionmaker

from .config import get_settings


class Base(DeclarativeBase):
    pass


def build_engine(database_url: str | None = None):
    settings = get_settings()
    url = database_url or settings.database_url
    kwargs: dict = {"future": True}
    if url.startswith("sqlite"):
        # SQLite: one connection per thread is fine for dev/tests; disable
        # pooling so in-memory DBs stay on a single connection.
        kwargs["connect_args"] = {"check_same_thread": False}
        from sqlalchemy.pool import StaticPool

        kwargs["poolclass"] = StaticPool
    else:
        kwargs.update(
            pool_size=5,
            max_overflow=10,
            pool_pre_ping=True,
            pool_recycle=1800,
        )
    return create_engine(url, **kwargs)


engine = build_engine()
SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False, future=True)


def get_db():
    """FastAPI dependency: yields a session, closes it afterwards."""
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
