# MOATH Save Companion Server — REST API Contract (v1)

Base URL: `https://<your-hosting-domain>` or a LAN address such as
`http://192.168.1.10:8000` (server-local example: `http://127.0.0.1:8000`).

Authentication: when `SAVE_SERVER_API_KEY` is set, every route except
`GET /health` requires header `X-API-Key: <key>`. Production must set a key.
The iOS app stores the key in Keychain and sends it only to the configured
server origin.

## Endpoints (17)

| Method | Path | Auth | Inputs | Result |
| --- | --- | --- | --- | --- |
| `GET` | `/health` | No | — | `HealthResponse` |
| `GET` | `/api/v1/engine/status` | Yes | — | active adapter + upstream Save Garage probe |
| `POST` | `/api/v1/save-garage/inspect` | Yes | multipart `file` | JSAV validity, blocks, money scan |
| `POST` | `/api/v1/save-garage/money/patch` | Yes | multipart `file`, `changes_json` array | backup/edit metadata + `download_url` |
| `POST` | `/api/v1/save-garage/savedit/apply` | Yes | multipart `file`, `edits_json` | backup/edit metadata + `download_url` |
| `POST` | `/api/v1/save-garage/checklist/read` | Yes | multipart `file` | `{filename, checklist}` |
| `POST` | `/api/v1/save-garage/checklist/apply` | Yes | multipart `file`, optional `choice_json` | backup/edit metadata + `download_url` |
| `POST` | `/api/v1/save-garage/garage/read` | Yes | multipart `file` | `{filename, garage}` |
| `POST` | `/api/v1/save-garage/garage/apply` | Yes | multipart `file`, `choice_json` | backup/edit metadata + `download_url` |
| `POST` | `/api/v1/save-garage/share/vehicle/read` | Yes | JSON `{code?, file?}` | `{vehicles: ...}` |
| `POST` | `/api/v1/save-garage/share/outfit/read` | Yes | JSON `{code?, file?}` | outfit-share payload |
| `POST` | `/api/v1/saves/inspect` | Yes | multipart `file` | reference `SaveSummary` |
| `POST` | `/api/v1/saves/edit` | Yes | multipart `file`, `edits_json` | `EditResult` |
| `POST` | `/api/v1/jobs/edit` | Yes | multipart `file`, `edits_json` | HTTP 202 `JobStatus` |
| `GET` | `/api/v1/jobs/{job_id}` | Yes | — | `JobStatus` (`queued`/`running`/`completed`/`failed`) |
| `GET` | `/api/v1/saves/{backup_id}/download?variant=edited\|original` | Yes | — | bytes + `X-Save-SHA256` |
| `GET` | `/api/v1/backups` | Yes | — | recent backup metadata |

Route inventory: 1 health + 1 engine status + 9 Save Garage + 6
reference/job/backup routes = 17. Earlier drafts omitted Save Garage routes.

## Formats and limits

- Reference adapter: `MSE1` container or plain UTF-8 JSON; extensions
  `.save`, `.sav`, `.bin`, `.sarc`, `.json`.
- Save Garage routes additionally accept `.dat`, `.jsav`, `.asav`, `.zip`.
- Default maximum upload: 25 MiB (`SAVE_SERVER_MAX_UPLOAD_BYTES`).
- Empty file or unsupported extension: HTTP 400. Oversize: HTTP 413.
  Invalid save/edit payload: HTTP 400 or 422 depending on route.
  Missing/invalid API key: HTTP 401. Missing job/backup: HTTP 404.
- If the upstream Save Garage engine is not mounted, all
  `/api/v1/save-garage/*` routes return HTTP 503 with the mounting message;
  `/api/v1/engine/status` still returns 200 and reports `mounted: false`.

## Safety invariants

- Originals are stored separately from edited artifacts and are never
  overwritten by an edit.
- Download responses include `X-Save-SHA256`; clients must verify it and the
  expected edited SHA-256 before saving a separate local copy.
- Xbox Connected Storage is not accessed server-side
  (`xbox_connected_storage: "unsupported_server_side"`).
