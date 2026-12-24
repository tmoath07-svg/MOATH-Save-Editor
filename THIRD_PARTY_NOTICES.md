# Third-party notices

Based on Save Garage by NotHGM (https://github.com/NotHGM/save-garage)

MOATH Save Editor and its optional Companion Server are a modified,
unofficial project. They are not the official Save Garage, and NotHGM does
not make, check, or support them. MOATH Save Editor uses its own name and
must use its own logo; no Save Garage logo/icon is bundled as a mark.

## Save Garage engine mounting

The upstream Save Garage engine is **not vendored** in this repository or in
the iOS app. `scripts/mount-save-garage.sh` downloads the pinned upstream
release `v1.68.0` (commit `da8146b590c906e305907dce0ddb3785ef7634c6`) into
the ignored local `SaveGarage/` directory and verifies `LICENSE`, `NOTICE`,
`CREDITS.md`, and the required engine modules before use through
`SAVE_GARAGE_ENGINE_DIR`.

Save Garage is licensed under GNU GPLv3 with additional terms under GPLv3
Section 7 in its `NOTICE`, including:

1. Keep its `NOTICE` and the exact attribution line above, with its link, in
   documentation and in-app legal/credits notices.
2. Clearly mark modified versions as modified and unofficial; do not suggest
   NotHGM makes, checks, or supports them.
3. Do not use the names “Save Garage” or “NotHGM” to request money or redirect
   Save Garage support/payment links.
4. A distributed modified version must use a different name and logo.

If you convey the engine or a work based on it, you must also satisfy GPLv3
source-code, license, copyright-notice, and change-marking obligations for
the exact material conveyed. The mounted copy's own `LICENSE`, `NOTICE`, and
`CREDITS.md` control; this summary does not replace them.

Artwork, screenshots, fonts, icons, and other non-GPL assets described in the
upstream `NOTICE` are not bundled by the mounting script's verification and
must not be redistributed unless their own rights allow it. In particular,
GTA VI artwork is © Rockstar Games / Take-Two Interactive and is not covered
by the GPL.

Official Save Garage releases are published at
https://github.com/NotHGM/save-garage/releases. Optional support link from the
upstream request: https://savegarage.dev/support
