"""Real upstream Save Garage (`NotHGM/save-garage` v1.68.0) integration adapter.

All 8 core portable modules are wired directly using verified bare imports
(`SaveGarage/engine` on `sys.path`):
  1. xboxsave     -> detect, check_jsav
  2. platforms    -> inspect(name, data)
  3. money        -> scan(b), patch(b, changes)
  4. savedit      -> apply(b, edits)
  5. vehicleshare -> read(body)
  6. outfitshare  -> read(body)
  7. checklist    -> read(b), apply(b, choice)
  8. garage       -> read(b), apply(b, choice)

Excluded non-server components:
  - PS5 Data Transfer local listener (ports 1004-1006)
  - engine/xbox_cloud/native_bridge.py (Windows Xbox app/Gaming Services broker)
  - Third-party decryption service credentials (GarlicSaves)
"""
from __future__ import annotations

import hashlib
import importlib
import inspect
import os
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any


class SaveGarageNotMountedError(RuntimeError):
    """Raised when the upstream Save Garage `engine/` directory is not available."""


class SaveGarageOperationError(ValueError):
    """Raised when the real Save Garage engine rejects a file or edit payload."""


PORTABLE_MODULES = (
    "xboxsave",
    "platforms",
    "money",
    "savedit",
    "vehicleshare",
    "outfitshare",
    "checklist",
    "garage",
)

EXCLUDED_NON_SERVER_COMPONENTS = (
    "PS5 Data Transfer local listener (ports 1004-1006)",
    "engine/xbox_cloud/native_bridge.py (Windows Xbox app/Gaming Services broker)",
    "GarlicSaves third-party decryption credentials/session flow",
)


@dataclass(frozen=True)
class SaveGarageProbe:
    engine_dir: str | None
    mounted: bool
    notice_present: bool
    license_present: bool
    loaded_modules: dict[str, bool]
    missing_modules: list[str]
    discovered_callables: dict[str, list[str]] = field(default_factory=dict)
    excluded_components: list[str] = field(default_factory=lambda: list(EXCLUDED_NON_SERVER_COMPONENTS))
    message: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "engine_dir_configured": self.engine_dir is not None,
            "mounted": self.mounted,
            "notice_present": self.notice_present,
            "license_present": self.license_present,
            "loaded_modules": self.loaded_modules,
            "missing_modules": self.missing_modules,
            "discovered_callables": self.discovered_callables,
            "excluded_components": self.excluded_components,
            "message": self.message,
        }


def _resolve_engine_paths(engine_dir: str | Path | None = None) -> tuple[Path | None, Path | None]:
    raw = engine_dir or os.getenv("SAVE_GARAGE_ENGINE_DIR")
    if not raw:
        return None, None
    root = Path(raw).expanduser().resolve()
    engine_pkg = root / "engine"
    if engine_pkg.is_dir():
        return root, engine_pkg
    if (root / "xboxsave.py").is_file():
        return root.parent, root
    return root, engine_pkg


def probe_upstream_engine(engine_dir: str | Path | None = None) -> SaveGarageProbe:
    """Inspect whether an upstream Save Garage `engine/` checkout is mounted and importable."""
    root, engine_pkg = _resolve_engine_paths(engine_dir)
    if root is None or engine_pkg is None:
        return SaveGarageProbe(
            engine_dir=None,
            mounted=False,
            notice_present=False,
            license_present=False,
            loaded_modules={},
            missing_modules=list(PORTABLE_MODULES),
            message=(
                "SAVE_GARAGE_ENGINE_DIR is not set. Mount the upstream NotHGM/save-garage "
                "source directory (containing engine/, NOTICE, and LICENSE) to enable real engine integration."
            ),
        )

    notice_present = (root / "NOTICE").is_file()
    license_present = (root / "LICENSE").is_file()

    if not engine_pkg.is_dir():
        return SaveGarageProbe(
            engine_dir=str(root),
            mounted=False,
            notice_present=notice_present,
            license_present=license_present,
            loaded_modules={},
            missing_modules=list(PORTABLE_MODULES),
            message=f"Expected '{engine_pkg}' directory containing upstream Save Garage modules.",
        )

    if str(engine_pkg) not in sys.path:
        sys.path.insert(0, str(engine_pkg))

    loaded: dict[str, bool] = {}
    missing: list[str] = []
    callables: dict[str, list[str]] = {}

    for mod_name in PORTABLE_MODULES:
        try:
            mod = importlib.import_module(mod_name)
            loaded[mod_name] = True
            callables[mod_name] = sorted(
                name
                for name, obj in inspect.getmembers(mod, inspect.isfunction)
                if not name.startswith("_") and obj.__module__ == mod.__name__
            )
        except Exception:
            loaded[mod_name] = False
            missing.append(mod_name)

    mounted = len(missing) == 0
    if mounted and (not notice_present or not license_present):
        msg = (
            f"All {len(PORTABLE_MODULES)} portable Save Garage modules loaded. "
            "WARNING: NOTICE and/or LICENSE file missing — include both before distributing "
            "to comply with GPLv3 Section 7."
        )
    elif mounted:
        msg = f"All {len(PORTABLE_MODULES)} portable Save Garage modules loaded with NOTICE and LICENSE verified."
    else:
        msg = f"Missing Save Garage modules: {', '.join(missing)}"

    return SaveGarageProbe(
        engine_dir=str(root),
        mounted=mounted,
        notice_present=notice_present,
        license_present=license_present,
        loaded_modules=loaded,
        missing_modules=missing,
        discovered_callables=callables,
        message=msg,
    )


class SaveGarageEngineAdapter:
    """Thin, real wrapper around all 8 portable upstream Save Garage `engine/` modules."""

    def __init__(self, engine_dir: str | Path | None = None) -> None:
        self.probe = probe_upstream_engine(engine_dir)
        if not self.probe.mounted:
            raise SaveGarageNotMountedError(self.probe.message)
        self.xboxsave = importlib.import_module("xboxsave")
        self.platforms = importlib.import_module("platforms")
        self.money = importlib.import_module("money")
        self.savedit = importlib.import_module("savedit")
        self.vehicleshare = importlib.import_module("vehicleshare")
        self.outfitshare = importlib.import_module("outfitshare")
        self.checklist = importlib.import_module("checklist")
        self.garage = importlib.import_module("garage")

    def _require_valid_jsav(self, data: bytes) -> None:
        try:
            self.xboxsave.check_jsav(data)
        except Exception as exc:
            raise SaveGarageOperationError(f"Input is not a valid decrypted JSAV save: {exc}") from exc

    def _verify_output_jsav(self, new_bytes: bytes) -> None:
        try:
            self.xboxsave.check_jsav(new_bytes)
        except Exception as exc:
            raise SaveGarageOperationError(f"Output JSAV verification failed: {exc}") from exc

    def inspect_upload(self, data: bytes, filename: str) -> dict[str, Any]:
        detected = self.xboxsave.detect(data)
        platform_info = self.platforms.inspect(filename, data)
        result: dict[str, Any] = {
            "filename": filename,
            "size_bytes": len(data),
            "sha256": hashlib.sha256(data).hexdigest(),
            "xboxsave_detect": detected,
            "platform_inspect": platform_info,
            "jsav_valid": False,
            "money_scan": None,
            "errors": [],
        }

        if detected.get("format") == "jsav" or data[:4] == b"JSAV":
            try:
                n_code, n_script = self.xboxsave.check_jsav(data)
                result["jsav_valid"] = True
                result["jsav_blocks"] = {"code": n_code, "script": n_script}
                try:
                    result["money_scan"] = self.money.scan(data)
                except Exception as exc:
                    result["errors"].append(f"money.scan: {type(exc).__name__}: {exc}")
            except Exception as exc:
                result["errors"].append(f"xboxsave.check_jsav: {exc}")

        return result

    def patch_money(self, data: bytes, changes: list[dict[str, Any]]) -> tuple[bytes, Any]:
        self._require_valid_jsav(data)
        try:
            new_bytes, log = self.money.patch(data, changes)
        except Exception as exc:
            raise SaveGarageOperationError(f"money.patch failed: {exc}") from exc
        self._verify_output_jsav(new_bytes)
        return new_bytes, log

    def apply_savedit(self, data: bytes, edits: Any) -> Any:
        self._require_valid_jsav(data)
        try:
            return self.savedit.apply(data, edits)
        except Exception as exc:
            raise SaveGarageOperationError(f"savedit.apply failed: {exc}") from exc

    def read_checklist(self, data: bytes) -> Any:
        self._require_valid_jsav(data)
        try:
            return self.checklist.read(data)
        except Exception as exc:
            raise SaveGarageOperationError(f"checklist.read failed: {exc}") from exc

    def apply_checklist(self, data: bytes, choice: Any = None) -> tuple[bytes, Any]:
        self._require_valid_jsav(data)
        try:
            out = self.checklist.apply(data, choice)
        except Exception as exc:
            raise SaveGarageOperationError(f"checklist.apply failed: {exc}") from exc
        new_bytes, log = out if isinstance(out, tuple) else (out, {})
        self._verify_output_jsav(new_bytes)
        return new_bytes, log

    def read_garage(self, data: bytes) -> Any:
        self._require_valid_jsav(data)
        try:
            return self.garage.read(data)
        except Exception as exc:
            raise SaveGarageOperationError(f"garage.read failed: {exc}") from exc

    def apply_garage(self, data: bytes, choice: Any) -> tuple[bytes, Any]:
        self._require_valid_jsav(data)
        try:
            out = self.garage.apply(data, choice)
        except Exception as exc:
            raise SaveGarageOperationError(f"garage.apply failed: {exc}") from exc
        new_bytes, log = out if isinstance(out, tuple) else (out, {})
        self._verify_output_jsav(new_bytes)
        return new_bytes, log

    def read_vehicle_share(self, body: dict[str, Any]) -> Any:
        try:
            return self.vehicleshare.read(body)
        except Exception as exc:
            raise SaveGarageOperationError(str(exc)) from exc

    def read_outfit_share(self, body: dict[str, Any]) -> Any:
        try:
            return self.outfitshare.read(body)
        except Exception as exc:
            raise SaveGarageOperationError(str(exc)) from exc
