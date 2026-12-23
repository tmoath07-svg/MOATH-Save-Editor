"""Pydantic schemas for the MOATH Save Companion Server REST API."""
from __future__ import annotations

from datetime import datetime
from typing import Any, Literal

from pydantic import BaseModel, Field


class HealthResponse(BaseModel):
    status: Literal["ok"] = "ok"
    service: str
    version: str
    environment: str
    xbox_connected_storage: str = "unsupported_server_side"


class SaveSummary(BaseModel):
    format_id: str
    filename: str
    size_bytes: int
    sha256: str
    schema_version: int
    player_name: str | None = None
    money: int | None = None
    completion_percent: float | None = None
    notes: list[str] = Field(default_factory=list)


class EditRequest(BaseModel):
    money: int | None = Field(default=None, ge=0, le=2_147_483_647)
    player_name: str | None = Field(default=None, min_length=1, max_length=64)
    completion_percent: float | None = Field(default=None, ge=0.0, le=100.0)


class EditResult(BaseModel):
    backup_id: str
    original_sha256: str
    edited_sha256: str
    edited_filename: str
    edited_size_bytes: int
    changes_applied: dict[str, Any]
    download_url: str


class BackupInfo(BaseModel):
    backup_id: str
    filename: str
    sha256: str
    size_bytes: int
    created_at: datetime


class JobStatus(BaseModel):
    job_id: str
    kind: str
    status: Literal["queued", "running", "completed", "failed"]
    created_at: datetime
    updated_at: datetime
    result: dict[str, Any] | None = None
    error: str | None = None
