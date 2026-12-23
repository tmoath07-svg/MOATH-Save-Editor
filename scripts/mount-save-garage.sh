#!/bin/sh
# Download and verify the pinned upstream Save Garage engine for LOCAL mounting.
# The engine is intentionally not vendored into this repository or the iOS app.
# It remains under GPLv3 + the additional terms in its NOTICE; keep LICENSE,
# NOTICE and CREDITS.md with any copy you convey, and do not convey artwork.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DEST=${SAVE_GARAGE_DEST:-"$ROOT/SaveGarage"}
TAG=${SAVE_GARAGE_TAG:-v1.68.0}
EXPECTED_COMMIT=${SAVE_GARAGE_COMMIT:-da8146b590c906e305907dce0ddb3785ef7634c6}
REPO_URL=${SAVE_GARAGE_REPO_URL:-https://github.com/NotHGM/save-garage.git}

if [ -e "$DEST" ] && [ ! -d "$DEST/.git" ]; then
  echo "Refusing to overwrite non-git path: $DEST" >&2
  exit 1
fi

if [ ! -d "$DEST/.git" ]; then
  git clone --depth 1 --branch "$TAG" "$REPO_URL" "$DEST"
fi

ACTUAL_COMMIT=$(git -C "$DEST" rev-parse HEAD)
if [ "$ACTUAL_COMMIT" != "$EXPECTED_COMMIT" ]; then
  echo "Save Garage commit mismatch: expected $EXPECTED_COMMIT, got $ACTUAL_COMMIT" >&2
  echo "Refusing to mount an unverified revision." >&2
  exit 1
fi

for file in LICENSE NOTICE CREDITS.md requirements.txt; do
  test -f "$DEST/$file" || { echo "Missing $DEST/$file" >&2; exit 1; }
done
for module in xboxsave platforms money savedit vehicleshare outfitshare checklist garage featurelib; do
  test -f "$DEST/engine/$module.py" || { echo "Missing engine module: $module" >&2; exit 1; }
done

echo "Save Garage $TAG mounted at: $DEST"
echo "Commit: $ACTUAL_COMMIT"
echo "Run: export SAVE_GARAGE_ENGINE_DIR=\"$DEST\""
echo "Then install: pip install -r Server/requirements.txt -r Server/requirements-save-garage.txt"
