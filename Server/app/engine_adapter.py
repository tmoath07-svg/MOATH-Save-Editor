"""Pluggable Save Engine adapter.

Currently implements a safe, self-contained binary container codec (`MSE1` magic header +
length-prefixed UTF-8 JSON payload + CRC32 checksum) so the server can be run, tested,
and integrated end-to-end immediately without bundling copyrighted game assets or
unverified decryption keys.

To attach your own GPLv3-compliant SaveGarage engine module later, implement
`SaveEngineAdapter` and swap the adapter in `main.py` — the HTTP API and iOS client
do not need to change.
"""
from __future__ import annotations

import hashlib
import json
import struct
import zlib
from dataclasses import dataclass
from typing import Any, Protocol

from .models import EditRequest, SaveSummary

MAGIC_MSE1 = b"MSE1"
HEADER_STRUCT = struct.Struct("<4sHII")  # magic, version, payload_len, crc32


class SaveFormatError(ValueError):
    """Raised when an uploaded save file is malformed, truncated, or unsupported."""


class SaveEngineAdapter(Protocol):
    def inspect(self, data: bytes, filename: str) -> SaveSummary: ...
    def apply_edits(self, data: bytes, filename: str, edits: EditRequest) -> tuple[bytes, dict[str, Any]]: ...


@dataclass(frozen=True)
class MSE1ContainerAdapter:
    """Reference adapter for MOATH Save Engine v1 test containers and plain JSON saves."""

    def _decode(self, data: bytes) -> tuple[dict[str, Any], str, int]:
        if not data:
            raise SaveFormatError("Save file is empty.")

        # Case 1: MSE1 binary container with CRC32 integrity verification.
        if data.startswith(MAGIC_MSE1):
            if len(data) < HEADER_STRUCT.size:
                raise SaveFormatError("MSE1 header is truncated.")
            magic, version, payload_len, expected_crc = HEADER_STRUCT.unpack_from(data, 0)
            if magic != MAGIC_MSE1:
                raise SaveFormatError("Invalid MSE1 magic bytes.")
            end = HEADER_STRUCT.size + payload_len
            if len(data) != end:
                raise SaveFormatError("MSE1 payload length mismatch (file may be truncated or corrupted).")
            payload = data[HEADER_STRUCT.size:end]
            actual_crc = zlib.crc32(payload) & 0xFFFFFFFF
            if actual_crc != expected_crc:
                raise SaveFormatError("MSE1 CRC32 checksum mismatch.")
            try:
                parsed = json.loads(payload.decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                raise SaveFormatError("MSE1 payload is not valid UTF-8 JSON.") from exc
            if not isinstance(parsed, dict):
                raise SaveFormatError("MSE1 payload root must be a JSON object.")
            return parsed, "mse1-container", version

        # Case 2: Raw UTF-8 JSON save payload (useful for local debugging & tests).
        stripped = data.lstrip()
        if stripped.startswith(b"{"):
            try:
                parsed = json.loads(data.decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                raise SaveFormatError("Invalid JSON save file.") from exc
            if not isinstance(parsed, dict):
                raise SaveFormatError("JSON save root must be an object.")
            return parsed, "json-save", int(parsed.get("schema_version", 1))

        raise SaveFormatError(
            "Unsupported save format. Expected an MSE1 container or UTF-8 JSON save. "
            "Encrypted console formats (PS5/Xbox) require a user-supplied, compliant engine adapter."
        )

    @staticmethod
    def encode_mse1(payload_obj: dict[str, Any], version: int = 1) -> bytes:
        payload = json.dumps(payload_obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        crc = zlib.crc32(payload) & 0xFFFFFFFF
        return HEADER_STRUCT.pack(MAGIC_MSE1, version, len(payload), crc) + payload

    def inspect(self, data: bytes, filename: str) -> SaveSummary:
        parsed, format_id, schema_version = self._decode(data)
        digest = hashlib.sha256(data).hexdigest()
        notes: list[str] = []
        if format_id == "json-save":
            notes.append("Plain JSON save detected; MSE1 binary checksum header not present.")
        return SaveSummary(
            format_id=format_id,
            filename=filename,
            size_bytes=len(data),
            sha256=digest,
            schema_version=schema_version,
            player_name=parsed.get("player_name"),
            money=int(parsed["money"]) if "money" in parsed and parsed["money"] is not None else None,
            completion_percent=(
                float(parsed["completion_percent"])
                if "completion_percent" in parsed and parsed["completion_percent"] is not None
                else None
            ),
            notes=notes,
        )

    def apply_edits(
        self, data: bytes, filename: str, edits: EditRequest
    ) -> tuple[bytes, dict[str, Any]]:
        parsed, format_id, version = self._decode(data)
        changes: dict[str, Any] = {}

        if edits.money is not None and parsed.get("money") != edits.money:
            changes["money"] = {"before": parsed.get("money"), "after": edits.money}
            parsed["money"] = edits.money
        if edits.player_name is not None and parsed.get("player_name") != edits.player_name:
            changes["player_name"] = {
                "before": parsed.get("player_name"),
                "after": edits.player_name,
            }
            parsed["player_name"] = edits.player_name
        if (
            edits.completion_percent is not None
            and parsed.get("completion_percent") != edits.completion_percent
        ):
            changes["completion_percent"] = {
                "before": parsed.get("completion_percent"),
                "after": edits.completion_percent,
            }
            parsed["completion_percent"] = edits.completion_percent

        if format_id == "mse1-container":
            out_bytes = self.encode_mse1(parsed, version=version)
        else:
            out_bytes = json.dumps(parsed, ensure_ascii=False, indent=2).encode("utf-8")

        return out_bytes, changes
