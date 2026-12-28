#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../../.." && pwd)"
SKILL_NAME="urhox-ecs-framework"
SKILL_DIR="$ROOT_DIR/skills/$SKILL_NAME"
DIST_DIR="$ROOT_DIR/dist"
OUT_ZIP="$DIST_DIR/${SKILL_NAME}.zip"
HUB_DIR="$DIST_DIR/skillhub/$SKILL_NAME"
MAX_FILE_BYTES=512000

MODE="zip"
if [[ "${1:-}" == "--hub" ]]; then
  MODE="hub"
elif [[ "${1:-}" == "--all" ]]; then
  MODE="all"
fi

check_file_sizes() {
  local target_dir="$1"
  local oversized=0
  while IFS= read -r -d '' file; do
    local size
    size=$(wc -c < "$file")
    if (( size > MAX_FILE_BYTES )); then
      echo "ERROR: File exceeds TapTap SkillHub 500 KB limit ($size bytes): $file" >&2
      oversized=1
    fi
  done < <(find "$target_dir" -type f -print0)
  if (( oversized != 0 )); then
    exit 1
  fi
}

build_hub_dir() {
  rm -rf "$HUB_DIR"
  mkdir -p "$HUB_DIR"
  rsync -a \
    --exclude=".DS_Store" \
    --exclude="__MACOSX" \
    --exclude="*.sh" \
    --exclude="*.zip" \
    "$SKILL_DIR/" "$HUB_DIR/"
  check_file_sizes "$HUB_DIR"
  echo "Exported TapTap SkillHub clean directory (no .sh / .zip, all <= 500 KB): $HUB_DIR"
}

build_zip() {
  mkdir -p "$DIST_DIR"
  rm -f "$OUT_ZIP"
  (
    cd "$ROOT_DIR/skills"
    zip -r "$OUT_ZIP" "$SKILL_NAME" \
      -x "*.DS_Store" \
      -x "__MACOSX/*" \
      -x "$SKILL_NAME/scripts/package_skill.sh" \
      -x "*.zip"
  )
  echo "Packaged skill archive: $OUT_ZIP"
}

case "$MODE" in
  hub)
    build_hub_dir
    ;;
  all)
    build_hub_dir
    build_zip
    ;;
  *)
    build_zip
    ;;
esac
