#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../../.." && pwd)"
SKILL_NAME="urhox-ecs-framework"
SKILL_DIR="$ROOT_DIR/skills/$SKILL_NAME"
DIST_DIR="$ROOT_DIR/dist"
OUT_ZIP="$DIST_DIR/${SKILL_NAME}.zip"

mkdir -p "$DIST_DIR"
rm -f "$OUT_ZIP"

(
  cd "$ROOT_DIR/skills"
  zip -r "$OUT_ZIP" "$SKILL_NAME" -x "*.DS_Store" -x "__MACOSX/*"
)

echo "Packaged skill archive: $OUT_ZIP"
