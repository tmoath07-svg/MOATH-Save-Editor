"""Real end-to-end HTTP round-trip tests using a 100% synthetic JSAV v3 fixture.

No personal save files, encryption keys, or mocks are used. Every check runs the
REAL upstream Save Garage v1.68.0 `xboxsave.check_jsav`, `money.scan`, and `money.patch`
through our FastAPI endpoints, verifies immutable backups and SHA-256 integrity,
and rejects tampered/corrupted JSAV variants.
"""
from __future__ import annotations

import base64
import hashlib
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
_ENGINE_ROOT = Path(os.getenv("SAVE_GARAGE_ENGINE_DIR") or ROOT / "SaveGarage")
ENGINE_DIR = _ENGINE_ROOT if (_ENGINE_ROOT / "xboxsave.py").is_file() else _ENGINE_ROOT / "engine"
FIXTURE_PATH = Path(__file__).resolve().parent / "fixtures" / "synthetic_save_v3.jsav.b64"

sys.path.insert(0, str(ROOT / "Server"))
if ENGINE_DIR.is_dir() and str(ENGINE_DIR) not in sys.path:
    sys.path.insert(0, str(ENGINE_DIR))

from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


@unittest.skipUnless(
    ENGINE_DIR.is_dir() and FIXTURE_PATH.is_file(),
    "SaveGarage/engine or synthetic JSAV fixture not present.",
)
class TestSyntheticJsavRoundTrip(unittest.TestCase):
    def setUp(self) -> None:
        self.prev_env = os.environ.get("SAVE_GARAGE_ENGINE_DIR")
        os.environ["SAVE_GARAGE_ENGINE_DIR"] = str(_ENGINE_ROOT)
        self.tmpdir = tempfile.TemporaryDirectory()
        self.client = TestClient(
            create_app(
                settings=Settings(
                    api_key="synth-jsav-key",
                    backup_dir=Path(self.tmpdir.name) / "backups",
                    environment="test-synthetic-jsav",
                )
            )
        )
        self.headers = {"X-API-Key": "synth-jsav-key"}
        self.raw = base64.b64decode(FIXTURE_PATH.read_text(encoding="ascii"))

    def tearDown(self) -> None:
        if self.prev_env is None:
            os.environ.pop("SAVE_GARAGE_ENGINE_DIR", None)
        else:
            os.environ["SAVE_GARAGE_ENGINE_DIR"] = self.prev_env
        self.tmpdir.cleanup()

    def test_01_inspect_synthetic_jsav_passes_real_check_and_money_scan(self) -> None:
        resp = self.client.post(
            "/api/v1/save-garage/inspect",
            headers=self.headers,
            files={"file": ("synthetic.jsav", io.BytesIO(self.raw), "application/octet-stream")},
        )
        self.assertEqual(resp.status_code, 200, resp.text)
        body = resp.json()
        self.assertTrue(body["jsav_valid"], body["errors"])
        self.assertEqual(body["jsav_blocks"], {"code": 3, "script": 0})
        self.assertEqual(body["money_scan"]["statCash"], [12500, None])
        values = [item["value"] for item in body["money_scan"]["items"]]
        self.assertIn(12500, values)
        self.assertIn(3500, values)

    def test_02_money_patch_roundtrip_updates_cash_and_stats_preserves_original_and_bank(self) -> None:
        import money, xboxsave

        changes = [{"inv": 0, "idx": 1, "value": 12500, "newValue": 18000}]
        patch_resp = self.client.post(
            "/api/v1/save-garage/money/patch",
            headers=self.headers,
            files={"file": ("synthetic.jsav", io.BytesIO(self.raw), "application/octet-stream")},
            data={"changes_json": json.dumps(changes)},
        )
        self.assertEqual(patch_resp.status_code, 200, patch_resp.text)
        meta = patch_resp.json()
        self.assertTrue(any(e.get("what") == "inventory" and e.get("to") == 18000 for e in meta["log"]))
        self.assertTrue(any(e.get("what") == "stat_cash" for e in meta["log"]))

        # Download edited copy & verify SHA-256 + real JSAV v3 integrity + re-read values.
        dl_edited = self.client.get(meta["download_url"], headers=self.headers)
        self.assertEqual(dl_edited.status_code, 200)
        edited_bytes = dl_edited.content
        self.assertEqual(hashlib.sha256(edited_bytes).hexdigest(), meta["edited_sha256"])
        self.assertEqual(xboxsave.check_jsav(edited_bytes), (3, 0))

        rescanned = money.scan(edited_bytes)
        self.assertEqual(rescanned["statCash"], [18000, None])
        by_idx = {item["idx"]: item["value"] for item in rescanned["items"]}
        self.assertEqual(by_idx[1], 18000)
        # Untouched bank row (idx 4) must remain 3500.
        self.assertEqual(by_idx[4], 3500)

        # Verify immutable original backup is untouched.
        dl_orig = self.client.get(
            f"/api/v1/saves/{meta['backup_id']}/download?variant=original",
            headers=self.headers,
        )
        self.assertEqual(dl_orig.status_code, 200)
        self.assertEqual(dl_orig.content, self.raw)

    def test_03_rejects_tampered_synthetic_jsav(self) -> None:
        # 1. Corrupt JSAV version field.
        bad_version = bytearray(self.raw)
        bad_version[4] = 9
        r1 = self.client.post(
            "/api/v1/save-garage/money/patch",
            headers=self.headers,
            files={"file": ("bad_ver.jsav", io.BytesIO(bytes(bad_version)), "application/octet-stream")},
            data={"changes_json": json.dumps([])},
        )
        self.assertEqual(r1.status_code, 422)

        # 2. Truncated JSAV.
        r2 = self.client.post(
            "/api/v1/save-garage/money/patch",
            headers=self.headers,
            files={"file": ("trunc.jsav", io.BytesIO(self.raw[:200]), "application/octet-stream")},
            data={"changes_json": json.dumps([])},
        )
        self.assertEqual(r2.status_code, 422)

        # 3. Tampered section hash inside index entry 0.
        bad_hash = bytearray(self.raw)
        bad_hash[16] ^= 0xFF
        r3 = self.client.post(
            "/api/v1/save-garage/money/patch",
            headers=self.headers,
            files={"file": ("bad_hash.jsav", io.BytesIO(bytes(bad_hash)), "application/octet-stream")},
            data={"changes_json": json.dumps([])},
        )
        self.assertEqual(r3.status_code, 422)


    def test_04_savedit_stat_rows_apply_and_protection(self) -> None:
        import featurelib as fl
        import money
        import savedit
        import xboxsave

        groups, tables = savedit.stat_rows(fl.Save(self.raw).text(fl.STATS))
        self.assertIn("$0x085ee24c", groups)
        self.assertIn("$0x97232209", groups)
        self.assertEqual(groups["$0x085ee24c"]["value"], [42])
        self.assertEqual(groups["$0x97232209"]["value"], [12500, 3500, 16000, 0])
        self.assertEqual(tables["owner"], [0, 1, 2])

        # Edit the non-protected int32 stat (42 -> 99) via real savedit.apply
        edited, log = savedit.apply(
            self.raw,
            {"stats": [{"group": "$0x085ee24c", "row": 0, "base": 0, "qual": 0, "owner": 1, "value": 42, "newValue": 99}]},
        )
        self.assertEqual(len(log), 1)
        self.assertEqual(log[0]["from"], 42)
        self.assertEqual(log[0]["to"], 99)
        self.assertEqual(xboxsave.check_jsav(edited), (3, 0))

        # Verify updated stat and untouched money mirrors
        groups2, _ = savedit.stat_rows(fl.Save(edited).text(fl.STATS))
        self.assertEqual(groups2["$0x085ee24c"]["value"], [99])
        self.assertEqual(groups2["$0x97232209"]["value"], [12500, 3500, 16000, 0])

        # Verify protected money-mirror edit is strictly refused by savedit.apply
        with self.assertRaises(savedit.SaveError) as ctx:
            savedit.apply(
                self.raw,
                {
                    "stats": [
                        {
                            "group": "$0x97232209",
                            "row": 0,
                            "base": money.STAT_CASH,
                            "qual": 0,
                            "owner": 1,
                            "value": 12500,
                            "newValue": 99999,
                        }
                    ]
                },
            )
        self.assertEqual(str(ctx.exception), "protected_stat")

    def test_05_checklist_read_via_api(self) -> None:
        resp = self.client.post(
            "/api/v1/save-garage/checklist/read",
            headers=self.headers,
            files={"file": ("synthetic_save_v3.jsav", io.BytesIO(self.raw), "application/octet-stream")},
        )
        self.assertEqual(resp.status_code, 200, resp.text)
        body = resp.json()
        self.assertTrue(body.get("ok", True))
        result = body["checklist"]
        self.assertEqual(len(result["lines"]), 35)
        self.assertIn("overall", result)
        self.assertEqual(result["overall"]["label"], "100% COMPLETION")

if __name__ == "__main__":
    unittest.main()
