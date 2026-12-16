# Upstream projects and reuse plan

This project will reuse existing open-source work where its license, architecture, and platform support allow it.

## Primary technical reference

### Noamb15 / gta6-save-to-anything
- Repository: https://github.com/Noamb15/gta6-save-to-anything
- License: MIT (verify the upstream LICENSE at the time of each vendoring operation).
- Relevant value: Rust-based GTA VI save parsing, integrity checks, and conversion logic.
- Planned use: evaluate and port the platform-independent save-container/parser pieces into `Core/`, preserving copyright and license notices and adding attribution.
- Not copied yet: this repository is currently a reference only. No upstream source files have been vendored into MOATH Save Editor.

Important platform boundary: the upstream Xbox cloud workflow relies on Windows/Xbox-app sign-in behavior. That transport layer is not an iOS implementation and will not be represented as supported by this app.

## Secondary reference

### NotHGM / save-garage
- Repository: https://github.com/NotHGM/save-garage
- License: GPL-3.0.
- Relevant value: save-editing UX, backup/restore model, validation status presentation, and documented save-field behavior.
- Planned use: study behavior and formats; only incorporate code if the project licensing is deliberately made GPL-3.0-compatible and all required notices/source obligations are met.
- No GPL source has been copied into this repository.

## Additional reference

### CoreyLyu76 / gta6-save-editor
- Repository: https://github.com/CoreyLyu76/gta6-save-editor
- License: GPL-3.0.
- Relevant value: story-save money-field model and local editor architecture.
- Planned use: technical reference only unless licensing is deliberately aligned with GPL-3.0.
- No source has been copied into this repository.

## Integration rules

1. Prefer portable parsing and validation code over desktop UI or operating-system-specific code.
2. Keep Xbox account authentication and cloud transport separate from local file parsing.
3. Do not embed passwords, account tokens, cookies, or credentials in the app or repository.
4. Keep an untouched original and verify edited output before export.
5. Add attribution, retain upstream copyright/license notices, and document every copied or adapted file.
6. Do not claim a field is editable until it has a fixture and a passing round-trip/integrity test.
7. Never claim iOS-to-Xbox cloud upload support until an officially supported, technically validated path exists.
