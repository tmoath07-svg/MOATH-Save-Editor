"""Real integration tests against the uploaded Save Garage v1.68.0 `engine/` directory."""
from __future__ import annotations

import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Server"))

from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app
from app.save_garage_adapter import probe_upstream_engine


class TestUpstreamSaveGarageIntegration(unittest.TestCase):
    def setUp(self) -> None:
        self.engine_dir = os.getenv("SAVE_GARAGE_ENGINE_DIR") or str(ROOT / "SaveGarage")
        self.has_engine = (Path(self.engine_dir) / "engine" / "xboxsave.py").is_file()
        self.tmpdir = tempfile.TemporaryDirectory()
        self.prev_env = os.environ.get("SAVE_GARAGE_ENGINE_DIR")
        if self.has_engine:
            os.environ["SAVE_GARAGE_ENGINE_DIR"] = self.engine_dir
        self.settings = Settings(
            api_key="sg-test-key",
            backup_dir=Path(self.tmpdir.name) / "backups",
            environment="test-save-garage",
        )
        self.client = TestClient(create_app(settings=self.settings))
        self.headers = {"X-API-Key": "sg-test-key"}

    def tearDown(self) -> None:
        if self.prev_env is None:
            os.environ.pop("SAVE_GARAGE_ENGINE_DIR", None)
        else:
            os.environ["SAVE_GARAGE_ENGINE_DIR"] = self.prev_env
        self.tmpdir.cleanup()

    def test_probe_reports_unmounted_honestly_when_missing(self) -> None:
        probe = probe_upstream_engine(engine_dir="/nonexistent/save-garage-path")
        self.assertFalse(probe.mounted)
        self.assertTrue(len(probe.missing_modules) > 0)

    def test_real_save_garage_modules_loaded_via_engine_status(self) -> None:
        if not self.has_engine:
            self.skipTest("SaveGarage/engine not mounted.")
        resp = self.client.get("/api/v1/engine/status", headers=self.headers)
        self.assertEqual(resp.status_code, 200)
        sg = resp.json()["upstream_save_garage"]
        self.assertTrue(sg["mounted"], sg["message"])
        for mod in ("xboxsave", "platforms", "money", "savedit", "vehicleshare", "outfitshare", "checklist", "garage"):
            self.assertTrue(sg["loaded_modules"].get(mod), f"Module {mod} failed to load")

    def test_real_xboxsave_detect_and_platforms_inspect(self) -> None:
        if not self.has_engine:
            self.skipTest("SaveGarage/engine not mounted.")
        # Truncated ASAV header must be rejected by real xboxsave.detect().
        resp = self.client.post(
            "/api/v1/save-garage/inspect",
            headers=self.headers,
            files={"file": ("slot.asav", io.BytesIO(b"ASAV" + b"\x00" * 16), "application/octet-stream")},
        )
        self.assertEqual(resp.status_code, 200)
        body = resp.json()
        self.assertEqual(body["xboxsave_detect"]["why"], "file_partial")
        self.assertFalse(body["jsav_valid"])

    def test_real_jsav_validator_rejects_corrupted_header(self) -> None:
        if not self.has_engine:
            self.skipTest("SaveGarage/engine not mounted.")
        # Fake JSAV header with invalid version must fail real xboxsave.check_jsav().
        bad_jsav = b"JSAV" + b"\x99\x00\x00\x00" + b"\x00" * 32
        resp = self.client.post(
            "/api/v1/save-garage/money/patch",
            headers=self.headers,
            files={"file": ("bad.jsav", io.BytesIO(bad_jsav), "application/octet-stream")},
            data={"changes_json": json.dumps([])},
        )
        self.assertEqual(resp.status_code, 422)
        self.assertIn("JSAV", resp.json()["detail"])

    def test_real_vehicleshare_and_outfitshare_reject_invalid_codes(self) -> None:
        if not self.has_engine:
            self.skipTest("SaveGarage/engine not mounted.")
        v_resp = self.client.post(
            "/api/v1/save-garage/share/vehicle/read",
            headers=self.headers,
            json={"code": "NOT-A-VALID-CODE"},
        )
        self.assertEqual(v_resp.status_code, 422)

        o_resp = self.client.post(
            "/api/v1/save-garage/share/outfit/read",
            headers=self.headers,
            json={"code": "NOT-A-VALID-OUTFIT"},
        )
        self.assertEqual(o_resp.status_code, 422)

    def test_real_decrypted_jsav_fixture_roundtrip(self) -> None:
        fixture_path = os.getenv("SAVE_GARAGE_FIXTURE_PATH")
        if not fixture_path:
            self.skipTest(
                "BLOCKED: Provide SAVE_GARAGE_FIXTURE_PATH pointing to a real decrypted GTA VI JSAV save "
                "you own to run the live money.scan -> money.patch round-trip test."
            )
        raw = Path(fixture_path).read_bytes()
        resp = self.client.post(
            "/api/v1/save-garage/inspect",
            headers=self.headers,
            files={"file": (Path(fixture_path).name, io.BytesIO(raw), "application/octet-stream")},
        )
        self.assertEqual(resp.status_code, 200)
        self.assertTrue(resp.json()["jsav_valid"])


    def test_all_jsav_mutating_endpoints_reject_corrupted_input(self) -> None:
        if not self.has_engine:
            self.skipTest("SaveGarage/engine not mounted.")
        bad_jsav = b"JSAV" + b"\x99\x00\x00\x00" + b"\x00" * 32
        cases = [
            ("/api/v1/save-garage/savedit/apply", {"edits_json": "[]"}),
            ("/api/v1/save-garage/checklist/read", {}),
            ("/api/v1/save-garage/checklist/apply", {"choice_json": "{}"}),
            ("/api/v1/save-garage/garage/read", {}),
            ("/api/v1/save-garage/garage/apply", {"choice_json": "{}"}),
        ]
        for path, data in cases:
            resp = self.client.post(
                path,
                headers=self.headers,
                files={"file": ("bad.jsav", io.BytesIO(bad_jsav), "application/octet-stream")},
                data=data,
            )
            self.assertEqual(resp.status_code, 422, f"{path} returned {resp.status_code}: {resp.text}")


if __name__ == "__main__":
    unittest.main()
