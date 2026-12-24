"""MOATH Save Companion Server — independent FastAPI backend."""
from __future__ import annotations

import json
from pathlib import Path
from typing import Annotated, Any

from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Response, UploadFile, status
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

from .backups import BackupStore
from .config import Settings, get_settings
from .engine_adapter import MSE1ContainerAdapter, SaveEngineAdapter, SaveFormatError
from .jobs import JobManager
from .models import BackupInfo, EditRequest, EditResult, HealthResponse, JobStatus, SaveSummary
from .save_garage_adapter import (
    SaveGarageEngineAdapter,
    SaveGarageNotMountedError,
    SaveGarageOperationError,
    probe_upstream_engine,
)
from .security import configure_safe_logging, sanitize_filename, verify_api_key


class ShareReadBody(BaseModel):
    code: str | None = None
    file: str | None = None


def create_app(
    settings: Settings | None = None,
    engine: SaveEngineAdapter | None = None,
) -> FastAPI:
    cfg = settings or get_settings()
    logger = configure_safe_logging(cfg.log_level)
    backups = BackupStore(cfg.backup_dir)
    jobs = JobManager()
    adapter: SaveEngineAdapter = engine or MSE1ContainerAdapter()

    app = FastAPI(
        title=cfg.app_name,
        version=cfg.version,
        description=(
            "Independent, optional backend for MOATH Save Editor. "
            "Validates, inspects, backs up, and edits uploaded save files without "
            "replacing local iOS editing. Xbox Connected Storage is NOT accessed server-side."
        ),
    )

    app.add_middleware(
        CORSMiddleware,
        allow_origins=list(cfg.allowed_origins),
        allow_credentials=False,
        allow_methods=["GET", "POST"],
        allow_headers=["Content-Type", "X-API-Key"],
    )

    def _require_auth(x_api_key: Annotated[str | None, Header()] = None) -> None:
        verify_api_key(cfg, x_api_key)

    def _get_save_garage() -> SaveGarageEngineAdapter:
        try:
            return SaveGarageEngineAdapter()
        except SaveGarageNotMountedError as exc:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=str(exc),
            ) from exc

    async def _read_and_validate(upload: UploadFile, allow_any_save_ext: bool = False) -> tuple[bytes, str]:
        safe_name = sanitize_filename(upload.filename)
        ext = Path(safe_name).suffix.lower()
        allowed = cfg.allowed_extensions + (".dat", ".jsav", ".asav", ".zip") if allow_any_save_ext else cfg.allowed_extensions
        if ext not in allowed:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Unsupported file extension '{ext}'. Allowed: {', '.join(allowed)}",
            )
        raw = await upload.read(cfg.max_upload_bytes + 1)
        if len(raw) > cfg.max_upload_bytes:
            raise HTTPException(
                status_code=status.HTTP_413_CONTENT_TOO_LARGE,
                detail=f"File exceeds maximum allowed size of {cfg.max_upload_bytes} bytes.",
            )
        if not raw:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Uploaded file is empty.",
            )
        return raw, safe_name

    def _save_backup_response(safe_name: str, raw: bytes, new_bytes: bytes, log_payload: Any) -> dict[str, Any]:
        edited_name = f"{Path(safe_name).stem}_edited{Path(safe_name).suffix}"
        backup_info, edited_sha = backups.save_pair(
            original_name=safe_name,
            original_bytes=raw,
            edited_name=edited_name,
            edited_bytes=new_bytes,
        )
        return {
            "backup_id": backup_info.backup_id,
            "original_sha256": backup_info.sha256,
            "edited_sha256": edited_sha,
            "edited_filename": edited_name,
            "edited_size_bytes": len(new_bytes),
            "log": log_payload,
            "download_url": f"/api/v1/saves/{backup_info.backup_id}/download?variant=edited",
        }

    @app.get("/health", response_model=HealthResponse, tags=["system"])
    def health() -> HealthResponse:
        return HealthResponse(
            service=cfg.app_name,
            version=cfg.version,
            environment=cfg.environment,
        )

    @app.get(
        "/api/v1/engine/status",
        dependencies=[Depends(_require_auth)],
        tags=["system"],
    )
    def engine_status() -> dict[str, Any]:
        probe = probe_upstream_engine()
        return {
            "active_adapter": adapter.__class__.__name__,
            "upstream_save_garage": probe.to_dict(),
        }

    # --- Real Save Garage v1.68.0 endpoints (all 8 portable modules wired) ---

    @app.post(
        "/api/v1/save-garage/inspect",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    async def save_garage_inspect(file: UploadFile = File(...)) -> dict[str, Any]:
        sg = _get_save_garage()
        raw, safe_name = await _read_and_validate(file, allow_any_save_ext=True)
        return sg.inspect_upload(raw, safe_name)

    @app.post(
        "/api/v1/save-garage/money/patch",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    async def save_garage_money_patch(
        file: UploadFile = File(...),
        changes_json: str = Form(...),
    ) -> dict[str, Any]:
        sg = _get_save_garage()
        raw, safe_name = await _read_and_validate(file, allow_any_save_ext=True)
        try:
            changes = json.loads(changes_json)
            if not isinstance(changes, list):
                raise ValueError("changes_json must be a JSON array.")
        except Exception as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
        try:
            new_bytes, patch_log = sg.patch_money(raw, changes)
        except SaveGarageOperationError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
        return _save_backup_response(safe_name, raw, new_bytes, patch_log)

    @app.post(
        "/api/v1/save-garage/savedit/apply",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    async def save_garage_savedit_apply(
        file: UploadFile = File(...),
        edits_json: str = Form(...),
    ) -> dict[str, Any]:
        sg = _get_save_garage()
        raw, safe_name = await _read_and_validate(file, allow_any_save_ext=True)
        try:
            edits = json.loads(edits_json)
        except Exception as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
        try:
            out = sg.apply_savedit(raw, edits)
            new_bytes, log_payload = out if isinstance(out, tuple) else (out, {})
            sg._verify_output_jsav(new_bytes)
        except SaveGarageOperationError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
        return _save_backup_response(safe_name, raw, new_bytes, log_payload)

    @app.post(
        "/api/v1/save-garage/checklist/read",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    async def save_garage_checklist_read(file: UploadFile = File(...)) -> dict[str, Any]:
        sg = _get_save_garage()
        raw, safe_name = await _read_and_validate(file, allow_any_save_ext=True)
        try:
            return {"filename": safe_name, "checklist": sg.read_checklist(raw)}
        except SaveGarageOperationError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc

    @app.post(
        "/api/v1/save-garage/checklist/apply",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    async def save_garage_checklist_apply(
        file: UploadFile = File(...),
        choice_json: str = Form("{}"),
    ) -> dict[str, Any]:
        sg = _get_save_garage()
        raw, safe_name = await _read_and_validate(file, allow_any_save_ext=True)
        try:
            choice = json.loads(choice_json) if choice_json else None
        except Exception as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
        try:
            new_bytes, log_payload = sg.apply_checklist(raw, choice)
        except SaveGarageOperationError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
        return _save_backup_response(safe_name, raw, new_bytes, log_payload)

    @app.post(
        "/api/v1/save-garage/garage/read",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    async def save_garage_garage_read(file: UploadFile = File(...)) -> dict[str, Any]:
        sg = _get_save_garage()
        raw, safe_name = await _read_and_validate(file, allow_any_save_ext=True)
        try:
            return {"filename": safe_name, "garage": sg.read_garage(raw)}
        except SaveGarageOperationError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc

    @app.post(
        "/api/v1/save-garage/garage/apply",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    async def save_garage_garage_apply(
        file: UploadFile = File(...),
        choice_json: str = Form(...),
    ) -> dict[str, Any]:
        sg = _get_save_garage()
        raw, safe_name = await _read_and_validate(file, allow_any_save_ext=True)
        try:
            choice = json.loads(choice_json)
        except Exception as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
        try:
            new_bytes, log_payload = sg.apply_garage(raw, choice)
        except SaveGarageOperationError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
        return _save_backup_response(safe_name, raw, new_bytes, log_payload)

    @app.post(
        "/api/v1/save-garage/share/vehicle/read",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    def save_garage_vehicle_share_read(body: ShareReadBody) -> dict[str, Any]:
        sg = _get_save_garage()
        payload = {k: v for k, v in body.model_dump().items() if v is not None}
        try:
            vehicles = sg.read_vehicle_share(payload)
        except SaveGarageOperationError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
        return {"vehicles": vehicles}

    @app.post(
        "/api/v1/save-garage/share/outfit/read",
        dependencies=[Depends(_require_auth)],
        tags=["save-garage"],
    )
    def save_garage_outfit_share_read(body: ShareReadBody) -> dict[str, Any]:
        sg = _get_save_garage()
        payload = {k: v for k, v in body.model_dump().items() if v is not None}
        try:
            return sg.read_outfit_share(payload)
        except SaveGarageOperationError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc

    # --- Reference MSE1/JSON endpoints (unchanged for backward compatibility) ---

    @app.post(
        "/api/v1/saves/inspect",
        response_model=SaveSummary,
        dependencies=[Depends(_require_auth)],
        tags=["saves"],
    )
    async def inspect_save(file: UploadFile = File(...)) -> SaveSummary:
        raw, safe_name = await _read_and_validate(file)
        try:
            summary = adapter.inspect(raw, safe_name)
        except SaveFormatError as exc:
            logger.warning("Rejected invalid save file name=%s reason=%s", safe_name, str(exc))
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
        logger.info("Inspected save name=%s size=%d format=%s", safe_name, len(raw), summary.format_id)
        return summary

    @app.post(
        "/api/v1/saves/edit",
        response_model=EditResult,
        dependencies=[Depends(_require_auth)],
        tags=["saves"],
    )
    async def edit_save(
        file: UploadFile = File(...),
        edits_json: str = Form(...),
    ) -> EditResult:
        raw, safe_name = await _read_and_validate(file)
        try:
            edits = EditRequest.model_validate_json(edits_json)
        except Exception as exc:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid edits_json payload.",
            ) from exc

        try:
            edited_bytes, changes = adapter.apply_edits(raw, safe_name, edits)
        except SaveFormatError as exc:
            logger.warning("Rejected edit for invalid save name=%s reason=%s", safe_name, str(exc))
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc

        stem = Path(safe_name).stem
        ext = Path(safe_name).suffix
        edited_name = f"{stem}_edited{ext}"

        backup_info, edited_sha = backups.save_pair(
            original_name=safe_name,
            original_bytes=raw,
            edited_name=edited_name,
            edited_bytes=edited_bytes,
        )
        logger.info(
            "Edited save backup_id=%s orig_size=%d edited_size=%d fields=%s",
            backup_info.backup_id,
            len(raw),
            len(edited_bytes),
            list(changes.keys()),
        )
        return EditResult(
            backup_id=backup_info.backup_id,
            original_sha256=backup_info.sha256,
            edited_sha256=edited_sha,
            edited_filename=edited_name,
            edited_size_bytes=len(edited_bytes),
            changes_applied=changes,
            download_url=f"/api/v1/saves/{backup_info.backup_id}/download?variant=edited",
        )

    @app.post(
        "/api/v1/jobs/edit",
        response_model=JobStatus,
        status_code=status.HTTP_202_ACCEPTED,
        dependencies=[Depends(_require_auth)],
        tags=["jobs"],
    )
    async def submit_edit_job(
        file: UploadFile = File(...),
        edits_json: str = Form(...),
    ) -> JobStatus:
        raw, safe_name = await _read_and_validate(file)
        try:
            edits = EditRequest.model_validate_json(edits_json)
        except Exception as exc:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid edits_json payload.",
            ) from exc

        def _work() -> dict:
            edited_bytes, changes = adapter.apply_edits(raw, safe_name, edits)
            edited_name = f"{Path(safe_name).stem}_edited{Path(safe_name).suffix}"
            backup_info, edited_sha = backups.save_pair(
                original_name=safe_name,
                original_bytes=raw,
                edited_name=edited_name,
                edited_bytes=edited_bytes,
            )
            return EditResult(
                backup_id=backup_info.backup_id,
                original_sha256=backup_info.sha256,
                edited_sha256=edited_sha,
                edited_filename=edited_name,
                edited_size_bytes=len(edited_bytes),
                changes_applied=changes,
                download_url=f"/api/v1/saves/{backup_info.backup_id}/download?variant=edited",
            ).model_dump()

        return jobs.submit("save_edit", _work)

    @app.get(
        "/api/v1/jobs/{job_id}",
        response_model=JobStatus,
        dependencies=[Depends(_require_auth)],
        tags=["jobs"],
    )
    def get_job(job_id: str) -> JobStatus:
        job = jobs.get(job_id)
        if job is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Job not found.")
        return job

    @app.get(
        "/api/v1/saves/{backup_id}/download",
        dependencies=[Depends(_require_auth)],
        tags=["saves"],
    )
    def download_save(backup_id: str, variant: str = "edited") -> Response:
        try:
            data, filename, sha256 = backups.get_artifact(backup_id, variant=variant)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc
        except FileNotFoundError as exc:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc)) from exc
        except RuntimeError as exc:
            logger.error("Integrity failure on backup_id=%s", backup_id)
            raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc)) from exc

        return Response(
            content=data,
            media_type="application/octet-stream",
            headers={
                "Content-Disposition": f'attachment; filename="{filename}"',
                "X-Save-SHA256": sha256,
                "X-Save-Variant": variant,
            },
        )

    @app.get(
        "/api/v1/backups",
        response_model=list[BackupInfo],
        dependencies=[Depends(_require_auth)],
        tags=["backups"],
    )
    def list_backups() -> list[BackupInfo]:
        return backups.list_backups()

    return app


app = create_app()
