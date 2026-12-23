"""Security utilities: secret-redacting log filter, API key auth, and filename sanitization."""
from __future__ import annotations

import hmac
import logging
import re
from pathlib import Path

from fastapi import Header, HTTPException, status

from .config import Settings

_SECRET_PATTERNS = re.compile(
    r"(?i)(authorization|bearer|token|password|secret|api[-_]?key|cookie|x-api-key)\s*[:=]\s*[^\s,;\"']+",
)
_SAFE_FILENAME = re.compile(r"[^A-Za-z0-9._-]+")


class SecretRedactingFilter(logging.Filter):
    """Prevents tokens, passwords, API keys, and auth headers from entering logs."""

    def filter(self, record: logging.LogRecord) -> bool:
        try:
            rendered = record.getMessage()
            redacted = _SECRET_PATTERNS.sub(lambda m: f"{m.group(1)}=[REDACTED]", rendered)
            if redacted != rendered:
                record.msg = redacted
                record.args = ()
        except Exception:
            pass
        return True


def configure_safe_logging(level: str = "INFO") -> logging.Logger:
    logger = logging.getLogger("moath_save_server")
    logger.setLevel(getattr(logging, level.upper(), logging.INFO))
    if not logger.handlers:
        handler = logging.StreamHandler()
        formatter = logging.Formatter(
            "%(asctime)s | %(levelname)s | %(name)s | %(message)s"
        )
        handler.setFormatter(formatter)
        handler.addFilter(SecretRedactingFilter())
        logger.addHandler(handler)
    return logger


def sanitize_filename(raw_name: str | None) -> str:
    if not raw_name:
        return "uploaded.save"
    # Strip any directory components (prevents path traversal like ../../etc/passwd).
    base = Path(raw_name.replace("\\", "/")).name
    cleaned = _SAFE_FILENAME.sub("_", base).strip("._")
    return cleaned[:120] or "uploaded.save"


def verify_api_key(settings: Settings, x_api_key: str | None = Header(default=None)) -> None:
    """Enforce X-API-Key when SAVE_SERVER_API_KEY is configured."""
    if not settings.api_key:
        return
    if not x_api_key or not hmac.compare_digest(x_api_key, settings.api_key):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing or invalid API key.",
        )
