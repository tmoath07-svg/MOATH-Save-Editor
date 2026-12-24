"""Immutable backup storage with SHA-256 verification."""
from __future__ import annotations

import hashlib
import json
import uuid
from datetime import datetime, timezone
from pathlib import Path

from .models import BackupInfo


class BackupStore:
    """Stores original uploads and edited artifacts separately; never overwrites originals."""

    def __init__(self, root_dir: Path) -> None:
        self.root_dir = root_dir
        self.root_dir.mkdir(parents=True, exist_ok=True)

    def _entry_dir(self, backup_id: str) -> Path:
        # Strict UUID validation prevents path traversal.
        uuid.UUID(backup_id)
        return self.root_dir / backup_id

    def save_pair(
        self,
        *,
        original_name: str,
        original_bytes: bytes,
        edited_name: str,
        edited_bytes: bytes,
    ) -> tuple[BackupInfo, str]:
        backup_id = str(uuid.uuid4())
        entry_dir = self._entry_dir(backup_id)
        entry_dir.mkdir(parents=True, exist_ok=False)

        original_sha = hashlib.sha256(original_bytes).hexdigest()
        edited_sha = hashlib.sha256(edited_bytes).hexdigest()
        created_at = datetime.now(timezone.utc)

        (entry_dir / "original.bin").write_bytes(original_bytes)
        (entry_dir / "edited.bin").write_bytes(edited_bytes)

        meta = {
            "backup_id": backup_id,
            "original_name": original_name,
            "original_sha256": original_sha,
            "original_size_bytes": len(original_bytes),
            "edited_name": edited_name,
            "edited_sha256": edited_sha,
            "edited_size_bytes": len(edited_bytes),
            "created_at": created_at.isoformat(),
        }
        (entry_dir / "meta.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")

        return (
            BackupInfo(
                backup_id=backup_id,
                filename=original_name,
                sha256=original_sha,
                size_bytes=len(original_bytes),
                created_at=created_at,
            ),
            edited_sha,
        )

    def get_artifact(self, backup_id: str, variant: str = "edited") -> tuple[bytes, str, str]:
        if variant not in ("original", "edited"):
            raise ValueError("Invalid variant.")
        entry_dir = self._entry_dir(backup_id)
        meta_path = entry_dir / "meta.json"
        bin_path = entry_dir / f"{variant}.bin"
        if not meta_path.is_file() or not bin_path.is_file():
            raise FileNotFoundError(f"Backup {backup_id} not found.")
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        data = bin_path.read_bytes()
        expected_sha = meta[f"{variant}_sha256"]
        actual_sha = hashlib.sha256(data).hexdigest()
        if actual_sha != expected_sha:
            raise RuntimeError("Backup integrity check failed (SHA-256 mismatch).")
        filename = meta[f"{variant}_name"]
        return data, filename, actual_sha

    def list_backups(self, limit: int = 50) -> list[BackupInfo]:
        entries: list[BackupInfo] = []
        for meta_path in sorted(
            self.root_dir.glob("*/meta.json"),
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )[:limit]:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            entries.append(
                BackupInfo(
                    backup_id=meta["backup_id"],
                    filename=meta["original_name"],
                    sha256=meta["original_sha256"],
                    size_bytes=meta["original_size_bytes"],
                    created_at=datetime.fromisoformat(meta["created_at"]),
                )
            )
        return entries
