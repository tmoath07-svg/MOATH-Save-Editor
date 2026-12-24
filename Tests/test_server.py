"""Automated verification suite for MOATH Save Companion Server.

Covers all 9 required scenarios:
1. Server startup & health endpoint
2. Receiving a valid save file
3. Parsing & inspecting save metadata
4. Editing sample data and creating an immutable backup
5. Exporting/downloading the modified file
6. Verifying output integrity (CRC32 + SHA-256)
7. Graceful isolation (API key auth, offline client design contract check)
8. Rejecting invalid/corrupted/disallowed/oversized/path-traversal files
9. Ensuring sensitive tokens/secrets are redacted from logs
"""
from __future__ import annotations

import hashlib
import io
import json
import logging
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Server"))

from fastapi.testclient import TestClient

from app.config import Settings
from app.engine_adapter import MSE1ContainerAdapter
from app.main import create_app
from app.security import SecretRedactingFilter


class TestSaveCompanionServer(unittest.TestCase):
    def setUp(self) -> None:
        self.tmpdir = tempfile.TemporaryDirectory()
        self.settings = Settings(
            api_key="test-secret-key-123",
            max_upload_bytes=1024 * 64,
            backup_dir=Path(self.tmpdir.name) / "backups",
            environment="test",
        )
        self.app = create_app(settings=self.settings)
        self.client = TestClient(self.app)
        self.headers = {"X-API-Key": "test-secret-key-123"}
        self.sample_payload = {
            "schema_version": 1,
            "player_name": "Moath",
            "money": 12500,
            "completion_percent": 42.5,
        }
        self.sample_mse1 = MSE1ContainerAdapter.encode_mse1(self.sample_payload)

    def tearDown(self) -> None:
        self.tmpdir.cleanup()

    def test_01_health_endpoint(self) -> None:
        resp = self.client.get("/health")
        self.assertEqual(resp.status_code, 200)
        body = resp.json()
        self.assertEqual(body["status"], "ok")
        self.assertEqual(body["xbox_connected_storage"], "unsupported_server_side")

    def test_02_03_inspect_valid_mse1_save(self) -> None:
        resp = self.client.post(
            "/api/v1/saves/inspect",
            headers=self.headers,
            files={"file": ("slot1.save", io.BytesIO(self.sample_mse1), "application/octet-stream")},
        )
        self.assertEqual(resp.status_code, 200)
        body = resp.json()
        self.assertEqual(body["format_id"], "mse1-container")
        self.assertEqual(body["player_name"], "Moath")
        self.assertEqual(body["money"], 12500)
        self.assertEqual(body["sha256"], hashlib.sha256(self.sample_mse1).hexdigest())

    def test_04_05_06_edit_backup_download_and_verify_integrity(self) -> None:
        edits = {"money": 999999, "completion_percent": 100.0}
        edit_resp = self.client.post(
            "/api/v1/saves/edit",
            headers=self.headers,
            files={"file": ("slot1.save", io.BytesIO(self.sample_mse1), "application/octet-stream")},
            data={"edits_json": json.dumps(edits)},
        )
        self.assertEqual(edit_resp.status_code, 200)
        result = edit_resp.json()
        self.assertEqual(result["changes_applied"]["money"], {"before": 12500, "after": 999999})
        self.assertEqual(result["changes_applied"]["completion_percent"], {"before": 42.5, "after": 100.0})

        # Download edited copy & verify SHA-256 + CRC32 container integrity.
        dl_edited = self.client.get(result["download_url"], headers=self.headers)
        self.assertEqual(dl_edited.status_code, 200)
        edited_bytes = dl_edited.content
        self.assertEqual(hashlib.sha256(edited_bytes).hexdigest(), result["edited_sha256"])
        self.assertEqual(dl_edited.headers.get("X-Save-SHA256"), result["edited_sha256"])

        inspected = MSE1ContainerAdapter().inspect(edited_bytes, "slot1_edited.save")
        self.assertEqual(inspected.money, 999999)
        self.assertEqual(inspected.completion_percent, 100.0)
        self.assertEqual(inspected.player_name, "Moath")

        # Original backup MUST remain untouched.
        backup_id = result["backup_id"]
        dl_orig = self.client.get(
            f"/api/v1/saves/{backup_id}/download?variant=original",
            headers=self.headers,
        )
        self.assertEqual(dl_orig.status_code, 200)
        self.assertEqual(dl_orig.content, self.sample_mse1)

    def test_07_auth_required_and_async_job(self) -> None:
        # Missing API key must be rejected when configured.
        unauth = self.client.get("/api/v1/backups")
        self.assertEqual(unauth.status_code, 401)

        # Submit background job and poll to completion.
        submit = self.client.post(
            "/api/v1/jobs/edit",
            headers=self.headers,
            files={"file": ("slot2.save", io.BytesIO(self.sample_mse1), "application/octet-stream")},
            data={"edits_json": json.dumps({"money": 50000})},
        )
        self.assertEqual(submit.status_code, 202)
        job_id = submit.json()["job_id"]

        final = None
        for _ in range(30):
            poll = self.client.get(f"/api/v1/jobs/{job_id}", headers=self.headers)
            self.assertEqual(poll.status_code, 200)
            final = poll.json()
            if final["status"] in ("completed", "failed"):
                break
            time.sleep(0.05)

        self.assertIsNotNone(final)
        self.assertEqual(final["status"], "completed")
        self.assertEqual(final["result"]["changes_applied"]["money"]["after"], 50000)

    def test_08_reject_invalid_files(self) -> None:
        # Disallowed extension.
        bad_ext = self.client.post(
            "/api/v1/saves/inspect",
            headers=self.headers,
            files={"file": ("malware.exe", io.BytesIO(b"MZ1234"), "application/octet-stream")},
        )
        self.assertEqual(bad_ext.status_code, 400)

        # Corrupted CRC32 in MSE1 container.
        corrupted = bytearray(self.sample_mse1)
        corrupted[-1] ^= 0xFF
        bad_crc = self.client.post(
            "/api/v1/saves/inspect",
            headers=self.headers,
            files={"file": ("corrupt.save", io.BytesIO(bytes(corrupted)), "application/octet-stream")},
        )
        self.assertEqual(bad_crc.status_code, 422)

        # Random garbage bytes.
        garbage = self.client.post(
            "/api/v1/saves/inspect",
            headers=self.headers,
            files={"file": ("junk.bin", io.BytesIO(b"\x00\x01\x02\x03not-a-save"), "application/octet-stream")},
        )
        self.assertEqual(garbage.status_code, 422)

        # Oversized upload.
        too_big = b"{" + b"a" * (self.settings.max_upload_bytes + 10) + b"}"
        big_resp = self.client.post(
            "/api/v1/saves/inspect",
            headers=self.headers,
            files={"file": ("huge.json", io.BytesIO(too_big), "application/json")},
        )
        self.assertEqual(big_resp.status_code, 413)

        # Path traversal filename must be sanitized and never escape backup_dir.
        traversal = self.client.post(
            "/api/v1/saves/inspect",
            headers=self.headers,
            files={"file": ("../../etc/passwd.save", io.BytesIO(self.sample_mse1), "application/octet-stream")},
        )
        self.assertEqual(traversal.status_code, 200)
        self.assertNotIn("/", traversal.json()["filename"])
        self.assertNotIn("..", traversal.json()["filename"])

    def test_09_log_filter_redacts_secrets(self) -> None:
        log_filter = SecretRedactingFilter()
        record = logging.LogRecord(
            name="moath_save_server",
            level=logging.INFO,
            pathname=__file__,
            lineno=1,
            msg="token=super_secret_xyz x-api-key: my-key-999 password=hunter2",
            args=(),
            exc_info=None,
        )
        self.assertTrue(log_filter.filter(record))
        msg = record.getMessage()
        self.assertNotIn("super_secret_xyz", msg)
        self.assertNotIn("my-key-999", msg)
        self.assertNotIn("hunter2", msg)
        self.assertIn("[REDACTED]", msg)


if __name__ == "__main__":
    unittest.main()
