#!/bin/zsh
set -euo pipefail

# Builds a standalone, self-contained macOS drag-and-drop installer DMG (`DroidDeck.dmg`)
# containing DroidDeck.app (with trimmed Google Emulator + ADB bundled) and an Applications symlink.

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DMG="${1:-$PROJECT_DIR/dist/DroidDeck.dmg}"

cd "$PROJECT_DIR"
./scripts/build-app.sh --local

APP_SRC="${PROJECT_DIR}/dist/DroidDeck.app"
if [[ ! -d "$APP_SRC" ]]; then
  echo "✗ 未找到打包产物：$APP_SRC" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d -t droiddeck-dmg)"
trap 'rm -rf "$STAGE_DIR"' EXIT

echo "▶ Staging DMG contents..."
/bin/cp -c -pR "$APP_SRC" "${STAGE_DIR}/DroidDeck.app" 2>/dev/null || /bin/cp -pR "$APP_SRC" "${STAGE_DIR}/DroidDeck.app"
ln -s /Applications "${STAGE_DIR}/Applications"

mkdir -p "$(dirname "$OUT_DMG")"
rm -f "$OUT_DMG"

echo "▶ Creating compressed installer DMG: ${OUT_DMG}..."
hdiutil create \
  -volname "DroidDeck" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$OUT_DMG" >/dev/null

echo "✓ Installer ready: ${OUT_DMG}"
du -sh "$OUT_DMG"
