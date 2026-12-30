#!/bin/zsh
set -euo pipefail

# Prepares a trimmed, self-contained Google Android Emulator (arm64 headless) + ADB runtime
# inside <repo>/Runtime/ so scripts/build-app.sh can embed it directly into DroidDeck.app.
# Preserves Google LLC's original Apple Developer ID signatures and com.apple.security.hypervisor entitlements.

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RUNTIME_DIR="${PROJECT_DIR}/Runtime"
SOURCE_SDK="${1:-$HOME/Library/Android/sdk}"

EMU_SRC="${SOURCE_SDK}/emulator"
ADB_SRC="${SOURCE_SDK}/platform-tools/adb"

if [[ ! -x "${EMU_SRC}/emulator" ]]; then
  echo "✗ 未找到模拟器内核：${EMU_SRC}/emulator" >&2
  echo "  用法：$0 [Android SDK 目录路径]" >&2
  exit 1
fi
if [[ ! -x "${ADB_SRC}" ]]; then
  echo "✗ 未找到 adb：${ADB_SRC}" >&2
  exit 1
fi

echo "▶ 正在准备内置引擎 Runtime（源 SDK：${SOURCE_SDK}）..."
TMP_DIR="$(mktemp -d -t droiddeck-runtime)"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "${TMP_DIR}/emulator/qemu/darwin-aarch64" "${TMP_DIR}/platform-tools"

# Copy with APFS CoW (`cp -c`) when possible to stay fast and preserve symlinks + signatures.
copy_item() {
  local src="$1"
  local dst="$2"
  /bin/cp -c -pR "$src" "$dst" 2>/dev/null || /bin/cp -pR "$src" "$dst"
}

# 1. Core emulator launcher & helpers (include bin64 for e2fsck/resize2fs; skip unused tools/headers)
for item in emulator emulator-check qemu-img crashpad_handler bin64 lib resources NOTICE.txt source.properties package.xml; do
  if [[ -e "${EMU_SRC}/${item}" ]]; then
    copy_item "${EMU_SRC}/${item}" "${TMP_DIR}/emulator/${item}"
  fi
done

# 2. Only arm64 headless QEMU binary (DroidDeck owns the native window via gRPC; no Qt/armel needed)
if [[ ! -x "${EMU_SRC}/qemu/darwin-aarch64/qemu-system-aarch64-headless" ]]; then
  echo "✗ 未找到 qemu-system-aarch64-headless" >&2
  exit 1
fi
copy_item "${EMU_SRC}/qemu/darwin-aarch64/qemu-system-aarch64-headless" \
          "${TMP_DIR}/emulator/qemu/darwin-aarch64/qemu-system-aarch64-headless"

# 3. lib64 minus Qt (~455MB saved!)
mkdir -p "${TMP_DIR}/emulator/lib64"
for entry in "${EMU_SRC}/lib64/"*; do
  name="$(basename "$entry")"
  [[ "$name" == "qt" ]] && continue
  copy_item "$entry" "${TMP_DIR}/emulator/lib64/${name}"
done

# 4. ADB binary
copy_item "${ADB_SRC}" "${TMP_DIR}/platform-tools/adb"

# Verify Google's original signatures & hypervisor entitlements remain intact on the core executables
codesign -vvv "${TMP_DIR}/emulator/qemu/darwin-aarch64/qemu-system-aarch64-headless"
codesign -vvv "${TMP_DIR}/platform-tools/adb"

# Quick smoke test of trimmed binaries
EMU_VER="$("${TMP_DIR}/emulator/emulator" -no-window -version 2>&1)"
ADB_VER="$("${TMP_DIR}/platform-tools/adb" version 2>&1)"
echo "$EMU_VER" | head -n 2
echo "$ADB_VER" | head -n 2

rm -rf "${RUNTIME_DIR}/emulator" "${RUNTIME_DIR}/platform-tools"
mkdir -p "${RUNTIME_DIR}"
mv "${TMP_DIR}/emulator" "${RUNTIME_DIR}/emulator"
mv "${TMP_DIR}/platform-tools" "${RUNTIME_DIR}/platform-tools"

echo "✓ 已准备内置精简引擎至：${RUNTIME_DIR}"
du -sh "${RUNTIME_DIR}/emulator" "${RUNTIME_DIR}/platform-tools" "${RUNTIME_DIR}"
