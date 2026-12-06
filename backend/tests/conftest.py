"""Test fixtures: in-memory SQLite + FastAPI TestClient.

Auth is exercised two ways:
- real dependency (no token -> 401) for unauthenticated tests;
- dependency override returning a fabricated CurrentUser for role tests.
"""

from __future__ import annotations

import os
import sys

os.environ.setdefault("DATABASE_URL", "sqlite://")
os.environ.setdefault("TELEGRAM_BOT_TOKEN", "test-bot-token")
os.environ.setdefault("SECRET_KEY", "test-secret")

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.auth import CurrentUser, get_current_user
from app.database import Base, get_db
from app.main import create_app
from app.models import Student, Teacher, User, UserRole

engine = create_engine("sqlite://", connect_args={"check_same_thread": False}, poolclass=StaticPool)
TestingSession = sessionmaker(bind=engine, autoflush=False, autocommit=False, future=True)


@pytest.fixture()
def db():
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    session = TestingSession()
    yield session
    session.close()


@pytest.fixture()
def client(db):
    app = create_app()

    def _get_db():
        yield db

    app.dependency_overrides[get_db] = _get_db
    with TestClient(app, raise_server_exceptions=False) as c:
        yield c
    app.dependency_overrides.clear()


def make_user(db, *, role: str = "student", email: str | None = None, real_name: str = "Test User") -> User:
    user = User(email=email, real_name=real_name, status="ok")
    db.add(user)
    db.flush()
    db.add(UserRole(user_id=user.id, role=role))
    db.commit()
    db.refresh(user)
    return user


def auth_as(app_client: TestClient, user: User, roles: list[str]):
    """Override get_current_user for the next requests on this client."""
    app = app_client.app
    app.dependency_overrides[get_current_user] = lambda: CurrentUser(user=user, roles=roles, auth_method="test")
    return app_client


def make_student(db, user: User, stream: str = "علوم تجريبية") -> Student:
    s = Student(user_id=user.id, stream=stream)
    db.add(s)
    db.commit()
    db.refresh(s)
    return s


def make_teacher(db, user: User, subject: str = "رياضيات") -> Teacher:
    t = Teacher(user_id=user.id, subject=subject)
    db.add(t)
    db.commit()
    db.refresh(t)
    return t
