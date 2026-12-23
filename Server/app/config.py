"""Environment-driven configuration for MOATH Save Engine Server."""
from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path


@dataclass(frozen=True)
class Settings:
    app_name: str = os.getenv("SAVE_SERVER_NAME", "MOATH Save Companion Server")
    version: str = os.getenv("SAVE_SERVER_VERSION", "0.1.0")
    environment: str = os.getenv("SAVE_SERVER_ENV", "development")
    # Never hardcode secrets; configure via environment variables in hosting dashboard.
    api_key: str | None = os.getenv("SAVE_SERVER_API_KEY") or None
    max_upload_bytes: int = int(os.getenv("SAVE_SERVER_MAX_UPLOAD_BYTES", str(25 * 1024 * 1024)))
    backup_dir: Path = field(
        default_factory=lambda: Path(os.getenv("SAVE_SERVER_BACKUP_DIR", "/tmp/moath_save_backups"))
    )
    allowed_origins: tuple[str, ...] = tuple(
        origin.strip()
        for origin in os.getenv("SAVE_SERVER_CORS_ORIGINS", "*").split(",")
        if origin.strip()
    )
    allowed_extensions: tuple[str, ...] = (".save", ".sav", ".bin", ".sarc", ".json")
    log_level: str = os.getenv("SAVE_SERVER_LOG_LEVEL", "INFO")


def get_settings() -> Settings:
    settings = Settings()
    settings.backup_dir.mkdir(parents=True, exist_ok=True)
    return settings
