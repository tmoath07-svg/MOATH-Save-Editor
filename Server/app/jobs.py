"""Lightweight background job manager for long-running save operations."""
from __future__ import annotations

import threading
import uuid
from datetime import datetime, timezone
from typing import Any, Callable

from .models import JobStatus


class JobManager:
    """Thread-safe in-memory job queue suitable for single-instance deployment."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._jobs: dict[str, JobStatus] = {}

    def submit(self, kind: str, fn: Callable[[], dict[str, Any]]) -> JobStatus:
        job_id = str(uuid.uuid4())
        now = datetime.now(timezone.utc)
        job = JobStatus(
            job_id=job_id,
            kind=kind,
            status="queued",
            created_at=now,
            updated_at=now,
        )
        with self._lock:
            self._jobs[job_id] = job

        def _runner() -> None:
            self._update(job_id, status="running")
            try:
                result = fn()
                self._update(job_id, status="completed", result=result)
            except Exception as exc:
                self._update(job_id, status="failed", error=str(exc))

        thread = threading.Thread(target=_runner, name=f"save-job-{job_id[:8]}", daemon=True)
        thread.start()
        return job

    def _update(
        self,
        job_id: str,
        *,
        status: str,
        result: dict[str, Any] | None = None,
        error: str | None = None,
    ) -> None:
        with self._lock:
            current = self._jobs.get(job_id)
            if current is None:
                return
            self._jobs[job_id] = current.model_copy(
                update={
                    "status": status,
                    "updated_at": datetime.now(timezone.utc),
                    "result": result,
                    "error": error,
                }
            )

    def get(self, job_id: str) -> JobStatus | None:
        with self._lock:
            return self._jobs.get(job_id)
