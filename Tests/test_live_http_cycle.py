"""Real TCP HTTP end-to-end test spawning a live uvicorn server process.

Verifies the exact HTTP cycle used by `App/Integration/SaveServerClient.swift`:
/health -> /api/v1/engine/status -> inspect -> edit -> backup -> download -> integrity.
"""
from __future__ import annotations

import hashlib
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
SERVER_DIR = ROOT / "Server"
sys.path.insert(0, str(SERVER_DIR))

from app.engine_adapter import MSE1ContainerAdapter


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class TestLiveHttpCycle(unittest.TestCase):
    def test_full_cycle_over_real_uvicorn_tcp(self) -> None:
        port = _free_port()
        api_key = "live-cycle-secret-key"
        with tempfile.TemporaryDirectory() as tmpdir:
            env = os.environ.copy()
            env.update(
                {
                    "SAVE_SERVER_ENV": "test-live",
                    "SAVE_SERVER_API_KEY": api_key,
                    "SAVE_SERVER_BACKUP_DIR": tmpdir,
                    "PYTHONPATH": str(SERVER_DIR),
                }
            )
            proc = subprocess.Popen(
                [
                    sys.executable,
                    "-m",
                    "uvicorn",
                    "app.main:app",
                    "--host",
                    "127.0.0.1",
                    "--port",
                    str(port),
                ],
                cwd=str(SERVER_DIR),
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            base_url = f"http://127.0.0.1:{port}"
            headers = {"X-API-Key": api_key}
            try:
                ready = False
                for _ in range(40):
                    try:
                        r = httpx.get(f"{base_url}/health", timeout=1.0, trust_env=False)
                        if r.status_code == 200:
                            ready = True
                            break
                    except Exception:
                        time.sleep(0.1)
                self.assertTrue(ready, "Live uvicorn server failed to become healthy.")

                # Engine status must report mounted state honestly either way.
                status_r = httpx.get(f"{base_url}/api/v1/engine/status", headers=headers, timeout=5.0, trust_env=False)
                self.assertEqual(status_r.status_code, 200)
                status_body = status_r.json()
                self.assertEqual(status_body["active_adapter"], "MSE1ContainerAdapter")
                upstream = status_body["upstream_save_garage"]
                if upstream["mounted"]:
                    self.assertEqual(upstream["missing_modules"], [])
                    self.assertTrue(all(upstream["loaded_modules"].values()))
                else:
                    self.assertTrue(upstream["missing_modules"])

                sample = MSE1ContainerAdapter.encode_mse1(
                    {
                        "schema_version": 1,
                        "player_name": "MoathLive",
                        "money": 5000,
                        "completion_percent": 15.0,
                    }
                )

                inspect_r = httpx.post(
                    f"{base_url}/api/v1/saves/inspect",
                    headers=headers,
                    files={"file": ("slot1.save", sample, "application/octet-stream")},
                    timeout=5.0,
                    trust_env=False,
                )
                self.assertEqual(inspect_r.status_code, 200)
                self.assertEqual(inspect_r.json()["money"], 5000)

                edit_r = httpx.post(
                    f"{base_url}/api/v1/saves/edit",
                    headers=headers,
                    files={"file": ("slot1.save", sample, "application/octet-stream")},
                    data={"edits_json": json.dumps({"money": 777777, "completion_percent": 99.5})},
                    timeout=5.0,
                    trust_env=False,
                )
                self.assertEqual(edit_r.status_code, 200)
                edit_body = edit_r.json()

                dl_edited = httpx.get(
                    f"{base_url}{edit_body['download_url']}",
                    headers=headers,
                    timeout=5.0,
                    trust_env=False,
                )
                self.assertEqual(dl_edited.status_code, 200)
                self.assertEqual(
                    hashlib.sha256(dl_edited.content).hexdigest(),
                    edit_body["edited_sha256"],
                )
                parsed = MSE1ContainerAdapter().inspect(dl_edited.content, "slot1_edited.save")
                self.assertEqual(parsed.money, 777777)
                self.assertEqual(parsed.completion_percent, 99.5)

                dl_orig = httpx.get(
                    f"{base_url}/api/v1/saves/{edit_body['backup_id']}/download?variant=original",
                    headers=headers,
                    timeout=5.0,
                    trust_env=False,
                )
                self.assertEqual(dl_orig.status_code, 200)
                self.assertEqual(dl_orig.content, sample)
            finally:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                if proc.stdout:
                    proc.stdout.close()
                if proc.stderr:
                    proc.stderr.close()


if __name__ == "__main__":
    unittest.main()
