#!/usr/bin/env bash
# Standard release build. Run after every code change.
# Produces 3 artifacts in ./releases/:
#   mediastudio-android-mobile.apk   (arm64-v8a, mobile)
#   mediastudio-android-x86.apk      (x86_64, PC/emulator)
#   mediastudio-ios-unsigned.ipa     (unsigned, sideload)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/app"
RELEASES_DIR="$ROOT_DIR/releases"
APK_OUT_DIR="$APP_DIR/build/app/outputs/flutter-apk"

cd "$APP_DIR"

echo "==> Cleaning mobile release artifacts in $RELEASES_DIR (keeping Windows packages)"
mkdir -p "$RELEASES_DIR"
for entry in "$RELEASES_DIR"/*; do
  [[ -e "$entry" ]] || continue
  case "$(basename "$entry")" in
    MediaStudio-Windows-x64|setup-windows) ;;
    *) rm -rf "$entry" ;;
  esac
done

echo "==> flutter pub get"
flutter pub get

# --target-platform keeps Flutter's expected APK set in sync with the two ABIs
# we build, so the tool does not look for a missing armeabi-v7a/x86 APK.
echo "==> Building Android release APKs (arm64-v8a + x86_64)"
flutter build apk --release --split-per-abi --obfuscate \
  --split-debug-info=build/symbols \
  --target-platform android-arm64,android-x64

cp "$APK_OUT_DIR/app-arm64-v8a-release.apk" "$RELEASES_DIR/mediastudio-android-mobile.apk"
cp "$APK_OUT_DIR/app-x86_64-release.apk" "$RELEASES_DIR/mediastudio-android-x86.apk"

echo "==> Building unsigned iOS IPA"
flutter build ipa --release --no-codesign --obfuscate \
  --split-debug-info=build/symbols-ios

IOS_IPA="$(find "$APP_DIR/build/ios/ipa" -maxdepth 1 -name '*.ipa' -print -quit 2>/dev/null || true)"
if [[ -z "$IOS_IPA" ]]; then
  echo "==> No .ipa exported (codesigning disabled); packaging unsigned .app"
  IOS_APP="$(find "$APP_DIR/build/ios/archive" -maxdepth 6 -path '*/Products/Applications/*.app' -print -quit 2>/dev/null || true)"
  if [[ -z "$IOS_APP" ]]; then
    echo "ERROR: could not find an unsigned iOS .app to package" >&2
    exit 1
  fi
  STAGE_DIR="$(mktemp -d)"
  mkdir -p "$STAGE_DIR/Payload"
  cp -R "$IOS_APP" "$STAGE_DIR/Payload/"
  ( cd "$STAGE_DIR" && zip -qry "$RELEASES_DIR/mediastudio-ios-unsigned.ipa" Payload )
  rm -rf "$STAGE_DIR"
else
  cp "$IOS_IPA" "$RELEASES_DIR/mediastudio-ios-unsigned.ipa"
fi

echo "==> Release artifacts"
ls -lh "$RELEASES_DIR"

echo "==> Verifying artifacts"
missing=0
for f in mediastudio-android-mobile.apk mediastudio-android-x86.apk mediastudio-ios-unsigned.ipa; do
  if [[ -s "$RELEASES_DIR/$f" ]]; then
    echo "  OK  $f"
  else
    echo "  MISSING  $f" >&2
    missing=1
  fi
done
if [[ "$missing" -ne 0 ]]; then
  exit 1
fi

MOBILE_APK="$RELEASES_DIR/mediastudio-android-mobile.apk"
MOBILE_BYTES="$(stat -f%z "$MOBILE_APK")"
MOBILE_LIMIT=$((100 * 1024 * 1024))
if (( MOBILE_BYTES >= MOBILE_LIMIT )); then
  echo "ERROR: mobile APK is $((MOBILE_BYTES / 1024 / 1024)) MB, expected under 100 MB" >&2
  exit 1
fi
echo "==> Done. Mobile APK is $((MOBILE_BYTES / 1024 / 1024)) MB (< 100 MB)."
