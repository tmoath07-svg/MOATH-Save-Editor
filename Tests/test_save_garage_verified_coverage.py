"""Deep verified coverage tests for all 8 real Save Garage v1.68.0 engine modules.

All tests below run against the REAL upstream `SaveGarage/engine/` code without mocks.
No personal save files are required; tests that need a real decrypted GTA VI `JSAV`
remain explicitly SKIPPED in `test_save_garage_integration.py`.
"""
from __future__ import annotations

import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
_ENGINE_ROOT = Path(os.getenv("SAVE_GARAGE_ENGINE_DIR") or ROOT / "SaveGarage")
ENGINE_DIR = _ENGINE_ROOT if (_ENGINE_ROOT / "xboxsave.py").is_file() else _ENGINE_ROOT / "engine"
sys.path.insert(0, str(ROOT / "Server"))
if ENGINE_DIR.is_dir() and str(ENGINE_DIR) not in sys.path:
    sys.path.insert(0, str(ENGINE_DIR))

from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


@unittest.skipUnless(ENGINE_DIR.is_dir(), "SaveGarage/engine not mounted.")
class TestSaveGarageVerifiedCoverage(unittest.TestCase):
    def setUp(self) -> None:
        self.prev_env = os.environ.get("SAVE_GARAGE_ENGINE_DIR")
        os.environ["SAVE_GARAGE_ENGINE_DIR"] = str(_ENGINE_ROOT)
        self.tmpdir = tempfile.TemporaryDirectory()
        self.client = TestClient(
            create_app(
                settings=Settings(
                    api_key="sg-cov-key",
                    backup_dir=Path(self.tmpdir.name) / "backups",
                    environment="test-coverage",
                )
            )
        )
        self.headers = {"X-API-Key": "sg-cov-key"}

    def tearDown(self) -> None:
        if self.prev_env is None:
            os.environ.pop("SAVE_GARAGE_ENGINE_DIR", None)
        else:
            os.environ["SAVE_GARAGE_ENGINE_DIR"] = self.prev_env
        self.tmpdir.cleanup()

    def test_01_xboxsave_crypto_and_compression_roundtrip(self) -> None:
        import xboxsave

        # PKCS#7 pad/unpad
        sample = b"MOATH-SAVE-TEST"
        padded = xboxsave.pkcs7_pad(sample)
        self.assertEqual(len(padded) % 16, 0)
        self.assertEqual(xboxsave.pkcs7_unpad(padded), sample)

        # LZ4 compress/decompress
        payload = b"A" * 100 + b"MOATH_SAVE_TEST" * 20
        compressed = xboxsave.lz4_compress(payload)
        self.assertLess(len(compressed), len(payload))
        self.assertEqual(xboxsave.lz4_decompress(compressed, len(payload)), payload)

        # Deterministic JOAAT signed hash & format detection
        self.assertEqual(xboxsave.joaat_signed(b"money"), 0xD08455B9)
        self.assertEqual(xboxsave.detect(b"ASAV" + b"\x00" * 10)["why"], "file_partial")
        self.assertEqual(xboxsave.detect(b"SLAYER1\x00" + b"\x00" * 10)["why"], "xbox_not_a_save")

    def test_02_platforms_manifest_and_hash_roundtrip(self) -> None:
        import platforms

        self.assertEqual(platforms.fnv1a64("test"), 0xF9E6E6EF197C2B25)
        raw_manifest = platforms.manifest("SARC0004", "Test Save", ["data"])
        self.assertEqual(platforms.parse_manifest(raw_manifest), ["SARC0004", "Test Save", "data"])

    def test_03_money_and_savedit_pure_utilities(self) -> None:
        import money, savedit

        self.assertEqual(money.joaat("cash"), 0x69E6CD7E)
        self.assertIsInstance(money.item_cap(0), int)
        self.assertGreater(money.item_cap(0), 0)
        self.assertIsInstance(savedit.is_protected("stat", 262), bool)

    def test_04_garage_and_checklist_pure_utilities(self) -> None:
        import checklist, garage

        self.assertEqual(garage.plate_layout("MO", "ATH"), b"MO   ATH")
        self.assertGreater(len(garage.paint_finishes()), 0)
        self.assertGreater(len(garage.police_models()), 0)
        self.assertIsInstance(checklist.overall_of({"a": 50, "b": 100}), float)

    def test_05_real_vehicleshare_sgv2_roundtrip_via_api(self) -> None:
        import vehicleshare

        car = {
            "model": "16186345",
            "preset": "00000000",
            "name": ["18da80ad", "f476ce8c"],
            "plate": "MO   ATH",
            "words": ["1135de7f"],
            "rows": [["53511513", "23c538be", False, 1]],
        }
        code = vehicleshare.encode(car)
        self.assertTrue(code.startswith("SGV2-"))

        # Verify through the real FastAPI endpoint.
        resp = self.client.post(
            "/api/v1/save-garage/share/vehicle/read",
            headers=self.headers,
            json={"code": code},
        )
        self.assertEqual(resp.status_code, 200, resp.text)
        decoded = resp.json()["vehicles"]
        self.assertEqual(len(decoded), 1)
        self.assertEqual(decoded[0]["model"], car["model"])
        self.assertEqual(decoded[0]["plate"], "MO   ATH")

        # File round-trip through API.
        file_text = vehicleshare.build_file([car])
        f_resp = self.client.post(
            "/api/v1/save-garage/share/vehicle/read",
            headers=self.headers,
            json={"file": file_text},
        )
        self.assertEqual(f_resp.status_code, 200, f_resp.text)
        self.assertEqual(f_resp.json()["vehicles"][0]["words"], car["words"])

    def test_06_real_outfitshare_sg2_roundtrip_via_api(self) -> None:
        import outfitshare

        code = outfitshare.encode("lucia", [["11111111", "22222222"]], "12345678", flag=0)
        self.assertTrue(code.startswith("SG2-"))

        # Verify through the real FastAPI endpoint.
        resp = self.client.post(
            "/api/v1/save-garage/share/outfit/read",
            headers=self.headers,
            json={"code": code},
        )
        self.assertEqual(resp.status_code, 200, resp.text)
        outfits = resp.json()["outfits"]
        self.assertEqual(len(outfits), 1)
        self.assertEqual(outfits[0]["character"], "lucia")

        # File round-trip through API.
        file_text = outfitshare.build_file(outfits)
        f_resp = self.client.post(
            "/api/v1/save-garage/share/outfit/read",
            headers=self.headers,
            json={"file": file_text},
        )
        self.assertEqual(f_resp.status_code, 200, f_resp.text)
        self.assertEqual(len(f_resp.json()["outfits"]), 1)


if __name__ == "__main__":
    unittest.main()
