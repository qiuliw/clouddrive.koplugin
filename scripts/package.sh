#!/usr/bin/env bash
set -euo pipefail

LABEL="${1:-}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clouddrive-pkg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

for bin in clouddrive-pan clouddrive-drives; do
  if [[ ! -f "$ROOT_DIR/engine/$bin" ]]; then
    echo "Error: missing $ROOT_DIR/engine/$bin. Run ./scripts/build-engine.sh first." >&2
    exit 1
  fi
done

PLUGIN_DIR="$STAGE_DIR/clouddrive.koplugin"
mkdir -p "$PLUGIN_DIR/engine"

cp "$ROOT_DIR"/*.lua "$ROOT_DIR/README.md" "$PLUGIN_DIR/"
cp -R "$ROOT_DIR/icons" "$PLUGIN_DIR/icons"
cp "$ROOT_DIR/engine/clouddrive-pan" \
   "$ROOT_DIR/engine/clouddrive-drives" \
   "$ROOT_DIR/engine/LICENSE" \
   "$ROOT_DIR/engine/NOTICE" \
   "$ROOT_DIR/engine/RCLONE-LICENSE" \
   "$ROOT_DIR/engine/THIRD-PARTY.txt" \
   "$PLUGIN_DIR/engine/"
find "$PLUGIN_DIR" -name '.DS_Store' -delete

mkdir -p "$DIST_DIR"
if [[ -n "$LABEL" ]]; then
  ZIP_PATH="$DIST_DIR/clouddrive.koplugin-${LABEL}.zip"
else
  ZIP_PATH="$DIST_DIR/clouddrive.koplugin.zip"
fi
rm -f "$ZIP_PATH"
(
  cd "$STAGE_DIR"
  zip -rq "$ZIP_PATH" clouddrive.koplugin
)

echo "==> Packaged $ZIP_PATH ($(du -h "$ZIP_PATH" | awk '{print $1}'))"
