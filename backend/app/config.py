"""KISM Ecosystem backend — environment-driven settings.

No secrets are hardcoded here. Every sensitive value comes from the
environment (or a local .env file, loaded only for local development).
See .env.example at the repo root for the full list.
"""

from __future__ import annotations

import json
import os
from functools import lru_cache
from typing import Literal

from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    app_env: Literal["development", "staging", "production"] = "development"
    secret_key: str = "change-me-in-production"
    database_url: str = "sqlite:///./kism_dev.db"
    firebase_project_id: str = ""
    # Full service-account JSON as a string, OR a path to the JSON file.
    # Never commit either. Leave empty to run in degraded mode (see auth.py).
    firebase_service_account_json: str = ""
    firebase_service_account_path: str = ""
    telegram_bot_token: str = ""
    # Server-to-server token shared by the backend and the Telegram bot
    # (BACKEND_SERVICE_TOKEN). The bot sends it as ``Bearer <token>`` on
    # its mirror writes. Empty == no service auth (fail closed: a
    # service-token check against an unset token never matches).
    # Never commit a real value; set it in the environment / Render.
    backend_service_token: str = ""
    cors_origins: list[str] = Field(default_factory=lambda: ["http://localhost:3000"])
    backend_url: str = "http://localhost:8000"
    admin_ids: list[int] = Field(default_factory=list)
    # Outbox worker tuning
    outbox_poll_interval_seconds: float = 5.0
    outbox_max_attempts: int = 5
    outbox_batch_size: int = 50

    @field_validator("cors_origins", mode="before")
    @classmethod
    def _split_cors(cls, v):
        if isinstance(v, str):
            v = v.strip()
            if v.startswith("["):
                return json.loads(v)
            return [o.strip() for o in v.split(",") if o.strip()]
        return v

    @field_validator("admin_ids", mode="before")
    @classmethod
    def _split_admin_ids(cls, v):
        if isinstance(v, str):
            v = v.strip()
            if v.startswith("["):
                return json.loads(v)
            return [int(x) for x in v.split(",") if x.strip()]
        return v

    @property
    def is_production(self) -> bool:
        return self.app_env == "production"

    @property
    def firebase_configured(self) -> bool:
        return bool(
            self.firebase_project_id
            and (self.firebase_service_account_json or self.firebase_service_account_path)
        )


@lru_cache
def get_settings() -> Settings:
    return Settings()
