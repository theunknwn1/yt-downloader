#!/usr/bin/env bash
# Builds a standalone Android arm64-v8a QuickJS (qjs) binary for yt-dlp EJS solving
# and places it at app/android/app/src/main/jniLibs/arm64-v8a/libqjs.so.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$ROOT_DIR/app/android/app/src/main/jniLibs/arm64-v8a"
OUT_BIN="$OUT_DIR/libqjs.so"

NDK_DIR="${ANDROID_NDK_HOME:-}"
if [[ -z "$NDK_DIR" ]]; then
  NDK_DIR="$(ls -d /opt/homebrew/share/android-commandlinetools/ndk/* 2>/dev/null | sort -V | tail -n 1 || true)"
fi
if [[ -z "$NDK_DIR" || ! -d "$NDK_DIR" ]]; then
  echo "ERROR: Android NDK not found. Set ANDROID_NDK_HOME and retry." >&2
  exit 1
fi

CC="$(find "$NDK_DIR/toolchains/llvm/prebuilt" -name "aarch64-linux-android24-clang" -print -quit)"
if [[ -z "$CC" ]]; then
  echo "ERROR: aarch64-linux-android24-clang not found in $NDK_DIR" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> Cloning quickjs-ng into $TMP_DIR"
git clone --depth 1 https://github.com/quickjs-ng/quickjs.git "$TMP_DIR/quickjs"

echo "==> Building arm64-v8a qjs with $CC"
cmake -S "$TMP_DIR/quickjs" -B "$TMP_DIR/build" \
  -DCMAKE_SYSTEM_NAME=Android \
  -DCMAKE_ANDROID_ARCH_ABI=arm64-v8a \
  -DCMAKE_ANDROID_NDK="$NDK_DIR" \
  -DCMAKE_SYSTEM_VERSION=24 \
  -DCMAKE_BUILD_TYPE=Release
cmake --build "$TMP_DIR/build" --target qjs -j4

mkdir -p "$OUT_DIR"
cp "$TMP_DIR/build/qjs" "$OUT_BIN"
chmod 0755 "$OUT_BIN"
echo "==> Installed $OUT_BIN ($(stat -f%z "$OUT_BIN") bytes)"
