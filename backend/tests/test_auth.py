"""API smoke + auth tests: health, unauthenticated denial, token rejection."""

from __future__ import annotations

import pytest

from app.auth import verify_telegram_init_data
import hashlib
import hmac
import json
import time
from urllib.parse import urlencode


def test_health_ok(client):
    r = client.get("/health")
    assert r.status_code == 200
    body = r.json()
    assert body["status"] == "ok"
    assert body["firebase_configured"] is False  # no service account in tests
    assert body["database"] == "sqlite"


def test_api_health_alias(client):
    r = client.get("/api/health")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"


def test_unauthenticated_access_denied(client):
    for path in ["/api/v1/users", "/api/v1/grades", "/api/v1/files", "/api/v1/lessons", "/api/v1/announcements",
                 "/api/v1/students", "/api/v1/teachers", "/api/v1/classes", "/api/v1/subjects",
                 "/api/v1/conversations", "/api/v1/notifications", "/api/v1/admin/sync-status"]:
        r = client.get(path)
        assert r.status_code == 401, f"{path} returned {r.status_code}"


def test_invalid_bearer_token_rejected(client):
    r = client.get("/api/v1/users/me", headers={"Authorization": "Bearer totally-fake-token"})
    # Firebase not configured in tests -> 503 degraded, never 200
    assert r.status_code in (401, 503)


def test_telegram_init_data_valid():
    bot_token = "test-bot-token"
    user = {"id": 123, "first_name": "Mounib", "username": "mounib"}
    pairs = {"auth_date": str(int(time.time())), "user": json.dumps(user, separators=(",", ":"))}
    check = "\n".join(f"{k}={pairs[k]}" for k in sorted(pairs))
    secret = hmac.new(b"WebAppData", bot_token.encode(), hashlib.sha256).digest()
    pairs["hash"] = hmac.new(secret, check.encode(), hashlib.sha256).hexdigest()
    result = verify_telegram_init_data(urlencode(pairs), bot_token)
    assert result["id"] == 123
    assert result["username"] == "mounib"


def test_telegram_init_data_bad_hash_rejected():
    import pytest

    with pytest.raises(ValueError, match="hash mismatch"):
        verify_telegram_init_data("auth_date=1700000000&user={}&hash=deadbeef", "test-bot-token")


def test_telegram_init_data_expired_rejected():
    import pytest

    bot_token = "test-bot-token"
    pairs = {"auth_date": "1000000000", "user": json.dumps({"id": 1})}
    check = "\n".join(f"{k}={pairs[k]}" for k in sorted(pairs))
    secret = hmac.new(b"WebAppData", bot_token.encode(), hashlib.sha256).digest()
    pairs["hash"] = hmac.new(secret, check.encode(), hashlib.sha256).hexdigest()
    with pytest.raises(ValueError, match="expired"):
        verify_telegram_init_data(urlencode(pairs), bot_token)


def test_telegram_login_flow(client, db):
    from urllib.parse import urlencode
    import hashlib, hmac, json, time

    bot_token = "test-bot-token"
    user = {"id": 777, "first_name": "Mounib", "username": "mounib"}
    pairs = {"auth_date": str(int(time.time())), "user": json.dumps(user, separators=(",", ":"))}
    check = "\n".join(f"{k}={pairs[k]}" for k in sorted(pairs))
    secret = hmac.new(b"WebAppData", bot_token.encode(), hashlib.sha256).digest()
    pairs["hash"] = hmac.new(secret, check.encode(), hashlib.sha256).hexdigest()
    r = client.post("/api/v1/auth/telegram", json={"init_data": urlencode(pairs)})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["access_token"].startswith("tg_")
    assert body["roles"] == ["student"]
    # The issued token authenticates
    r2 = client.get("/api/v1/users/me", headers={"Authorization": f"Bearer {body['access_token']}"})
    assert r2.status_code == 200
    assert r2.json()["real_name"].strip().startswith("Mounib")


# ---------------------------------------------------------------- service token (gap 5)
SERVICE_TOKEN = "test-service-token"


@pytest.fixture()
def service_token():
    """Configure a service token for the test, then restore (same
    pattern as tests/test_contract.py: mutate the cached settings)."""
    from app.config import get_settings

    settings = get_settings()
    old = settings.backend_service_token
    settings.backend_service_token = SERVICE_TOKEN
    yield SERVICE_TOKEN
    settings.backend_service_token = old


def test_wrong_service_token_returns_401_when_firebase_unconfigured(client, db, service_token):
    # Gap 5: Firebase is unconfigured in tests, so a presented Bearer
    # token that fails the service-token check used to fall through to
    # Firebase verification and come back 503 (degraded). A wrong
    # credential must be 401 — never a 503 that looks like an outage.
    from app.config import get_settings

    assert get_settings().firebase_configured is False
    r = client.get("/api/v1/users/me",
                   headers={"Authorization": "Bearer wrong-test-token"})
    assert r.status_code == 401, r.text


def test_correct_service_token_authenticates(client, db, service_token):
    r = client.get("/api/v1/users/me",
                   headers={"Authorization": f"Bearer {service_token}"})
    assert r.status_code == 200, r.text
    assert "admin" in r.json()["roles"]


def test_no_token_returns_401(client, db):
    # Existing behaviour, documented: no Authorization header at all
    # is a plain 401 "Not authenticated" (HTTPBearer auto_error=False
    # yields None credentials, rejected before any token check).
    r = client.get("/api/v1/users/me")
    assert r.status_code == 401
    assert r.json()["detail"] == "Not authenticated"
