# Save Garage iOS Port — Initial Technical Audit

Date: 2026-12-23
Target repository: `tmoath07-svg/MOATH-Save-Editor`
Upstream: `NotHGM/save-garage` (GPL-3.0)

## Verified repository state

- The target repository already contains a native SwiftUI iOS/iPadOS application scaffold.
- `App/ContentView.swift` contains an Arabic, dark-themed editor shell and references Xbox sign-in, save-container handling, money editing, catalog data, diagnostics, and upload-related UI.
- `.github/workflows/ios-unsigned.yml` already defines a macOS GitHub Actions build that packages an unsigned IPA artifact.
- `Core/Cargo.toml` defines a Rust static library crate, but its manifest currently has no dependencies.
- `docs/UPSTREAMS.md` records Save Garage as GPL-3.0 and currently treats it as a reference rather than vendored source.
- The upstream Save Garage README identifies its supported desktop environments as Windows, macOS, and Linux. Its Xbox Series X|S cloud-save workflow is explicitly Windows-only and uses the Xbox app on a PC.

## Porting implications

1. A desktop UI port is not sufficient. The native iOS app must preserve the actual save parsing, validation, editing, backup, and export behavior.
2. Xbox cloud download/restore is a separate platform integration. The upstream Windows Xbox-app flow cannot be represented as working on iOS without a separately validated, supported iOS-compatible transport.
3. The local document workflow must be implemented with iOS document-picker APIs and security-scoped file access. Import/export must be tested with real user-provided fixtures.
4. Save-editing features must not be marked functional until each field has a validated fixture, round-trip test, and integrity check.
5. Save Garage is GPL-3.0. Before copying or adapting its implementation, align the derivative project's licensing and preserve the required notices/source obligations. Do not copy code while leaving contradictory licensing statements in place.

## Required implementation milestones

- [ ] Inventory upstream modules and classify them as portable engine, desktop-only UI, Windows/Xbox transport, or platform-specific support.
- [ ] Complete a source-level dependency audit for the current iOS target.
- [ ] Establish GPL-3.0-compatible project licensing before incorporating GPL source.
- [ ] Integrate portable engine modules behind a Swift/Rust boundary where practical.
- [ ] Implement secure local import, untouched backup, validation, edit, and export flows.
- [ ] Port each editor domain with feature-level tests and parity checks against upstream behavior.
- [ ] Keep Xbox cloud transfer explicitly unavailable until an iOS-compatible supported method is proven.
- [ ] Run the macOS GitHub Actions build and device-level IPA installation/testing.
- [ ] Publish a feature parity matrix separating implemented, experimental, and unavailable features.

## Acceptance criteria

A successful IPA build is only a packaging milestone. The port is not complete until the supported editor features operate on real test saves, preserve originals, pass round-trip/integrity tests, and clearly report any unsupported cloud-transfer features.
