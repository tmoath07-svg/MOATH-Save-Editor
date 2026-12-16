# MOATH Save Editor

A native iOS/iPadOS application scaffold for inspecting and managing user-provided game-save files.

## Project status

**Early scaffold — not yet a functional GTA VI save editor.** No GTA VI/Xbox save format has been assumed or reverse-engineered here. Editing support will be added only for formats that can be validated with lawful, user-provided test files and documented structures.

## Open-source reuse

The implementation will reuse compatible open-source components rather than recreate everything. The primary technical reference is [Noamb15/gta6-save-to-anything](https://github.com/Noamb15/gta6-save-to-anything) (MIT), especially its portable Rust save-container and validation work. [Save Garage](https://github.com/NotHGM/save-garage) and [gta6-save-editor](https://github.com/CoreyLyu76/gta6-save-editor) are GPL-3.0 projects used as technical references; their code will not be copied unless licensing is aligned and required notices are preserved. See [docs/UPSTREAMS.md](docs/UPSTREAMS.md).

The upstream Xbox cloud workflow depends on Windows/Xbox-app sign-in behavior. That component is not directly portable to iOS, so local file editing and Xbox cloud transfer are treated as separate capabilities.

## Goals

- Native SwiftUI interface for iPhone and iPad.
- Import and export local files through Apple's document picker.
- Preserve an untouched backup before any future edit.
- Separate file inspection from format-specific editing.
- Rust core for portable parsing and validation where useful.
- GitHub Actions build producing an **unsigned IPA** artifact.

## Important limitations

- An unsigned IPA is not installable until it is signed by an appropriate signing method.
- Importing or exporting a local file does not automatically sync it to Xbox.
- Xbox cloud-save restoration and protected/encrypted save modification are not implemented.
- No support is claimed for adding game assets (vehicles, clothing, properties) that are not already present in a save or game build.

## Repository layout

- `App/` — SwiftUI application.
- `Core/` — Rust library for safe, format-agnostic parsing primitives.
- `.github/workflows/ios-unsigned.yml` — unsigned iOS build workflow.

## Build

The GitHub Actions workflow builds the iOS app on a macOS runner and packages the app bundle as `MOATH-Save-Editor.ipa`. The artifact is unsigned.

## Development

The first milestone is a stable local file-import/export shell. Format-specific support must include sample fixtures, validation tests, and backup/round-trip tests before any editing UI is enabled.
