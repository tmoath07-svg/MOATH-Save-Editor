# MOATH Save Companion Server — integration status

Date: 2026-12-23
Base: `ios-port/save-garage-integration` at `56a5138`, then local integration
commit `bf260cea8903f162f78caa2ad94c3ac3f53c14ea`
Branch: `integration/companion-server`

## Source archive

- `moath-save-companion-server.zip` arrived with 28 files.
- SHA-256: `f1b5862f3d87a83dbb65f4e071b95b9dd0bc9d46ba887cb109cbbe27a537d976`
- It contained the FastAPI server, API contract, tests/fixtures, deployment
  files, engine-mounting guide, NOTICE, and a reference
  `App/Integration/SaveServerClient.swift`.
- The server files were integrated into this repository (`Server/`, `API/`,
  server tests/fixtures, `NOTICE`, server CI). The archive's root README is
  preserved as `Server/README.md` so it does not overwrite the app README.
- The provided Swift client was merged with the safer configurable-address
  client from `bf260ce` instead of replacing it wholesale: address validation,
  disabled-by-default behavior, separate-copy saving, and checksum handling
  were retained, and typed methods for every real route were added.

## Real API

`Server/app/main.py` exposes 17 routes; see `API/contract.md` for the full
table. In short:

- `GET /health`, `GET /api/v1/engine/status`
- 9 Save Garage routes: inspect, money patch, savedit apply, checklist
  read/apply, garage read/apply, vehicle-share read, outfit-share read
- Reference routes: saves inspect/edit, jobs edit/status, artifact download,
  backups list
- Auth: `X-API-Key` on every route except `/health` when
  `SAVE_SERVER_API_KEY` is configured
- Multipart fields: `file`, plus `edits_json`, `changes_json`, or
  `choice_json` where applicable
- Downloads return `X-Save-SHA256`

The archive does **not** bundle the upstream Save Garage engine, and this
repository does not vendor it. `scripts/mount-save-garage.sh` downloads the
pinned upstream `v1.68.0` release (commit
`da8146b590c906e305907dce0ddb3785ef7634c6`) into the ignored local
`SaveGarage/` directory, verifies `LICENSE`/`NOTICE`/`CREDITS.md` and the
eight portable modules plus `featurelib`, and prints the
`SAVE_GARAGE_ENGINE_DIR` export. See `THIRD_PARTY_NOTICES.md`. Without a
mounted engine, status reports `mounted: false` and Save Garage routes return
HTTP 503; the reference MSE1/JSON adapter still works.

## iOS integration

- Companion card remains disabled by default; address is empty by default and
  configurable (LAN IP, `.local`, or HTTPS hosting domain). `localhost`
  warning is shown because it means the iOS device itself.
- API key is entered in a secure field and stored in Keychain
  (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), not UserDefaults.
- Connection test calls `/health` then `/api/v1/engine/status` and reports
  whether Save Garage is mounted.
- With a decrypted JSAV loaded locally, explicit confirmed actions are wired:
  Save Garage inspect, checklist/missions read, garage read, and money patch
  using the Money tab target values matched uniquely against the server
  `money_scan`. Ambiguous matches abort before patching.
- Every file-upload client method requires `userApprovedUpload: true`; the UI
  asks for confirmation before each upload. Nothing uploads automatically.
- Edited downloads are verified against both `X-Save-SHA256` (when present)
  and the expected edited SHA-256, then saved as a separate copy under
  `Documents/Exports/CompanionServer` with a share action. Local originals
  are never replaced.
- Typed client methods also cover reference inspect/edit, background jobs and
  polling, backups, savedit/checklist/garage apply, and vehicle/outfit share
  reads. Savedit/checklist-apply/garage-apply/share do not yet have dedicated
  payload-editing forms in the UI.
- Local editor/export and the local Save Garage-derived engine were not
  changed. ATS allows local networking only; arbitrary loads remain off.

## Verification performed

- Archive server suite without mounted engine:
  **25 tests run, 8 passed, 17 skipped, 0 failed**.
- Same suite with the real pinned Save Garage `v1.68.0` engine mounted:
  **25 tests run, 24 passed, 1 skipped, 0 failed**. The one justified skip
  needs a real decrypted JSAV fixture owned by the user; the synthetic JSAV
  fixture is explicitly synthetic, stored base64-encoded so its exact bytes
  (SHA-256 `e80a8830733e06e22968c7641f169be6ba9358c3bace73428a04208f20886bad`)
  survive text-only transport.
- Route matrix with mounted engine: **21 checks passed, 0 failed**, covering
  all 17 routes, eight loaded modules, synthetic JSAV inspect/money/savedit/
  checklist/garage/share rejection, reference edit/jobs/backups/downloads,
  original preservation, SHA-256, tampered JSAV, and auth. Checklist apply on
  the synthetic fixture honestly returns 422 `layout_changed` because that
  fixture lacks the overall-progress layout row.
- Swift client harness against live uvicorn: **16 checks passed** without the
  engine and **6 additional checks passed** with it mounted (engine status,
  JSAV inspect, checklist, garage, money patch + re-inspect at 18000).
- Static integration contract tests and Swift parsing are run separately;
  their counts are recorded in the delivery report for the final commit.
- iOS/Xcode build: **not run in the Linux environment**. Python, route-matrix,
  and Linux Swift results are not evidence of an iOS build. GitHub Actions is
  configured for contract tests, XCTest on a simulator, unsigned device
  build, Info.plist checks, server tests, and Docker builds when pushed.

## Remaining steps for iPad/iPhone readiness

1. Push `integration/companion-server` and open a PR so iOS CI and server CI
   actually run; fix any XcodeGen/XCTest/simulator issues they expose.
2. Run the server on a LAN computer or HTTPS host, set `SAVE_SERVER_API_KEY`
   outside Git, and enter its LAN/hosting address plus key in the app.
3. On the deployment machine, run `scripts/mount-save-garage.sh`, set
   `SAVE_GARAGE_ENGINE_DIR`, install upstream dependencies, and run the one
   remaining real-fixture test with a lawful decrypted JSAV you own.
4. Sign/install the IPA and test on physical iPad and iPhone: Local Network
   permission, health/engine status, inspect/checklist/garage/money patch,
   separate-copy download/share, stopped-server and wrong-key errors.
5. Do not publish the server or change its deployment settings without the
   owner's approval; production must use HTTPS and a strong API key.
