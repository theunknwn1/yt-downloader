# MediaStudio

## Overview

MediaStudio is a **Flutter app for Android, iOS, and Windows x64**. It downloads
YouTube videos and cleans video metadata entirely on the device. There is no web
frontend, no backend API, and no server-side processing. Everything runs
client-side.

Default download target for every video: **1080p, ~7000 kbps and 90fps** (the
stream closest to those targets among the available formats).

## Tech Stack

- Flutter 3.47 / Dart 3.13
- Android: `youtubedl-android` (yt-dlp + aria2c + bundled FFmpeg), Kotlin native
  bridge via Method/Event channels. Release ABIs: `arm64-v8a` (mobile) and
  `x86_64` (PC/emulator); 32-bit `armeabi-v7a`/`x86` are dropped. Long downloads
  run under a `dataSync` foreground service + `PARTIAL_WAKE_LOCK` with a
  persistent progress notification.
- iOS: `youtube_explode_dart` extractor + `ffmpeg_kit_flutter_new` FFmpeg
- Windows x64: `yt-dlp.exe` + `ffmpeg.exe` invoked through `dart:io` Process
  (`desktop_media_engine.dart`), with binaries bundled next to
  `mediastudio.exe` (PATH fallback) and output saved to
  `%USERPROFILE%\Downloads\MediaStudio`
- Dart packages: `file_picker`, `path_provider`, `share_plus`,
  `shared_preferences`, `gal`, `cupertino_icons`

## Repository Structure

```
yt-downloader/
├── app/            # Flutter application (Android + iOS)
│   ├── lib/
│   │   ├── main.dart
│   │   ├── models/video_info.dart        # models + shared format constants
│   │   ├── screens/home_screen.dart
│   │   ├── services/
│   │   │   ├── youtube_service.dart      # fetch + download pipeline
│   │   │   ├── stream_selector.dart      # 1080p / ~7000 kbps selection
│   │   │   ├── metadata_cleaner_service.dart
│   │   │   ├── desktop_media_engine.dart # Windows yt-dlp/ffmpeg Process engine
│   │   │   └── native_bridge.dart        # platform routing / Android bridge
│   │   ├── theme/app_theme.dart
│   │   └── widgets/                      # downloader, cleaner, settings
│   ├── android/
│   ├── ios/
│   ├── windows/
│   └── test/
├── releases/       # .apk + .ipa + Windows x64 package (recreated each run)
├── build_releases.sh # Standard release build script
├── skills/         # Agent skills. SEPARATE from the app. Do not edit.
└── PROJECT.md
```

## Key Decisions

- Removed the old FastAPI backend, web frontend, `deploy/`, `local-run/`, and
  `run.py`. The app is 100% offline/client-side.
- Removed `EngineMode` and the remote-server setting. No network calls to any
  self-hosted server remain.
- Stream selection targets the default target height `1080`, target bitrate
  `7000` kbps and target FPS `90` (`MediaFormatUtils.defaultTargetHeight` /
  `defaultTargetBitrateKbps` / `defaultTargetFps`). It prefers the highest
  resolution up to 1080p, then the FPS closest to 90, then the bitrate closest
  to 7000 kbps, then AVC/H.264.
- Android Safe Mode uses a low-memory lossless remux (strip metadata, video
  copy, AAC audio fallback) instead of a libx264 re-encode, which previously
  could exhaust memory and close the app. iOS Safe Mode still re-encodes with
  FFmpegKit.
- Android uses the native yt-dlp pipeline when available; iOS uses the pure-Dart
  extractor plus FFmpeg. Both merge to MP4 locally.
- `path_provider_android` and `shared_preferences_android` are pinned via
  `dependency_overrides` to their last MethodChannel versions (`2.2.23` /
  `2.4.28`). The newer JNI builds (`2.3.x` / `2.5.x`) abort with
  "JNI is not initialized" (SIGSEGV in `libdartjni` `FindClass`) on this device.
- Android no longer calls `path_provider` at runtime. Temp/documents paths come
  from the existing native storage channel (`getAppPaths`), because the pinned
  `path_provider_android` Pigeon channel was not connected on-device and threw
  `PlatformException(channel-error, ... getTemporaryPath)` during download.
  `path_provider` remains the fallback for non-Android platforms.
- Native init is decoupled from metadata fetch: `App.kt` exposes an `InitState`
  machine (`NOT_STARTED`/`INITIALIZING`/`READY`/`FAILED`), starts on a background
  thread in `Application.onCreate`, and is awaited (idempotent, synchronized)
  before yt-dlp calls. This removes the cold-start stall; Android shows a clear
  error instead of silently falling back to the Dart extractor.
- Download progress is structured: yt-dlp runs with `--newline --progress` and
  two `--progress-template` options (`MSPROG` for download bytes/speed/ETA and
  `MSPOST` for postprocessor/merge), parsed as 64-bit `Long`. Codecs come from
  `%(progress.info_dict.vcodec)s`/`acodec`; a `completedStreams` counter
  (`0` = video, `1` = audio when the selector contains `+`) keeps video→audio
  transitions monotonic. Phases: `fetchingMetadata` →
  `downloadingVideo`/`downloadingAudio` → `mergingFFmpeg` → `completed`/`failed`.
- YouTube downloads never use aria2c: `--downloader libaria2c.so` suppressed
  `MSPROG` and caused YouTube 403 throttling on 3h+ streams. `/live/<ID>` URLs
  are normalized to `watch?v=<ID>`; primary metadata and download calls use
  `yt-dlp`'s working default clients + `--force-ipv4` (falling back to
  `android_vr,tv` only on retry), without `--http-chunk-size 10M`, keeping
  `--concurrent-fragments 4 --retries 10 --fragment-retries 10` and fragment
  index fallback when `total_bytes` is absent on HLS streams.
- `App.kt` validates the `yt-dlp` Python zipapp (`isValidPythonZipapp`,
  handling the `#!/usr/bin/env python3` shebang before `PK\x03\x04` and EOCD
  check), runs a serialized startup update when below `2026.11.23` or >24h old
  (`awaitPendingUpdate` blocks `execute` until done), and resolves `libqjs.so`
  for QuickJS EJS solving.
- `MainActivity.kt` ensures remaining Android plugins (`file_picker`, `gal`,
  `path_provider`, `share_plus`, `shared_preferences`) register even when
  `FFmpegKitFlutterPlugin` throws `UnsatisfiedLinkError` due to excluded
  `libffmpegkit*.so`. Gallery save uses `MediaScannerConnection.scanFile`.
- `DownloadForegroundService` owns the active yt-dlp coroutine (service
  `SupervisorJob` scope), the latest progress event, and the wake lock. It
  replays the cached event when `ytdl_progress` re-attaches, survives activity
  destruction, and implements `onTimeout(startId, fgsType)` for the Android 15
  dataSync six-hour cap. Manifest uses `android:stopWithTask="false"`.
- Safe Mode is single-pass: native `downloadVideo` receives `safeMode` and adds
  `--postprocessor-args "Merger+ffmpeg:-map_metadata -1 -map_chapters -1
  -movflags +faststart"` to yt-dlp, avoiding a second full-file FFmpeg pass.
  Stopping a download shows a neutral "Download stopped" snackbar instead of a
  failure box.
- Android requests `POST_NOTIFICATIONS` at runtime before starting the
  foreground service, and checks All Files Access on Android 11+ before a
  download (warns, opens settings, and refuses to silently save into the hidden
  `Android/data` sandbox).
- Large files are guarded by a `StatFs` free-space check (requires ~2.2× the
  estimated size), downloaded into a `.tmp` subfolder on the same volume as the
  final `Downloads/MediaStudio` target, then moved with an atomic
  `rename()` (copy fallback) so partial files never appear as final.
- `skills/` is intentionally outside the app and untouched.

## Build / Release

**Standard command after every code change:**

```bash
./build_releases.sh
```

It wipes/recreates `releases/`, runs `flutter pub get`, builds Android release
APKs (`--split-per-abi --obfuscate --split-debug-info=build/symbols`, ABIs
`arm64-v8a` + `x86_64`), builds an unsigned iOS IPA, then prints and verifies:

- `releases/mediastudio-android-mobile.apk` (arm64-v8a, must stay under 100 MB)
- `releases/mediastudio-android-x86.apk` (x86_64)
- `releases/mediastudio-ios-unsigned.ipa` (unsigned, for sideloading)

Windows x64 is built on a Windows host (or GitHub Actions) because MSVC is
required. Run from PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\releases\MediaStudio-Windows-x64\build_windows.ps1
```

It produces `releases/MediaStudio-Windows-x64/mediastudio-windows-x64.zip`
(with `yt-dlp.exe`, `ffmpeg.exe`, and `ffprobe.exe` bundled) and copies it plus
`setup_and_install.py` into `releases/setup-windows/`.
`.github/workflows/build-windows-x64.yml` runs the same build on
`windows-latest` and uploads both folders as artifacts.

Manual equivalent (from `app/`):

```bash
flutter pub get
flutter build apk --release --split-per-abi --obfuscate \
  --split-debug-info=build/symbols --target-platform android-arm64,android-x64
flutter build ipa --release --no-codesign --obfuscate \
  --split-debug-info=build/symbols-ios
```

Gradle: `splits.abi` (`arm64-v8a`, `x86_64`) is used for split builds;
`ndk.abiFilters` (same two) for universal builds. They are mutually exclusive
because AGP rejects `abiFilters` alongside `splits.abi`. Packaging excludes
`lib/x86/**` and duplicate ffmpeg-kit `.so` files.

## Current Progress

- [x] Client-side only (server/web stack removed)
- [x] 1080p / ~7000 kbps / 90fps default selection for Android and iOS paths
- [x] Android Safe Mode stabilized (lossless remux + native crash guards)
- [x] Fixed native SIGSEGV on Android by removing the `jni`-based
  `path_provider_android` / `shared_preferences_android` versions
- [x] Routed Android temp/documents paths through the native channel, removing
  the `channel-error ... getTemporaryPath` failure on download
- [x] Repo reorganized (`mobile_app/` -> `app/`)
- [x] Android + iOS release artifacts rebuilt in `releases/`
- [x] Release ABIs limited to `arm64-v8a` + `x86_64` (32-bit ARM/x86 dropped)
- [x] Added `./build_releases.sh` as the standard release build (3 artifacts in `releases/`)
- [x] Structured download phases with 64-bit byte progress + merge indicator
- [x] Decoupled/one-time native init (no cold-start stall)
- [x] Foreground service + wake lock for 3h+ downloads
- [x] Removed aria2c from YouTube downloads (fixes frozen progress / 403s)
- [x] Service-owned download job + cached progress replay + FGS timeout handling
- [x] Single-pass Safe Mode via yt-dlp postprocessor args
- [x] Runtime notification permission + All Files Access pre-check
- [x] Clean "Download stopped" cancel UX
- [x] Disk-space check + atomic rename for 10 GB+ files
- [x] Windows x64 target: `yt-dlp.exe`/`ffmpeg.exe` Process engine, `/MT` runtime,
  guarded plugin calls, startup error UI, setup/installer package
- [x] Windows CI workflow (`.github/workflows/build-windows-x64.yml`)
- [x] Analyzer clean, tests passing

## Known Issues / Notes

- iOS artifact is unsigned (requires an Apple signing identity to install on a
  device or App Store).
- Android release signing uses the existing local keystore; it is git-ignored.
- Windows cannot be compiled on macOS; use a Windows host or the GitHub Actions
  workflow to generate `mediastudio-windows-x64.zip`.
- Windows still requires the Visual C++ 2015-2022 x64 runtime for
  `flutter_windows.dll`; `setup_and_install.py` checks and installs it.
- Live streams are rejected until they have ended.

## Pending Tasks

- Optionally expose target bitrate/resolution as user settings in the future.
- Add real-device download regression tests.
