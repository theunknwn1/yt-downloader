# MediaStudio

On-device YouTube downloader (targeting up to 1080p, ~7000 kbps, highest available FPS) and local video metadata cleaner built with Flutter for **Android**, **iOS**, and **Windows x64**.

## Repository Structure

```text
yt-downloader/
├── .github/
│   └── workflows/
│       └── build-windows-x64.yml   # Automated Windows x64 CI build + artifact upload
├── app/                            # Flutter project (lib/, android/, ios/, windows/, test/)
├── scripts/
│   ├── build_releases.sh           # Local Android APKs + unsigned iOS IPA build
│   ├── build_quickjs_android.sh    # Optional ARM64 QuickJS build helper
│   └── build_windows.ps1           # Local Windows x64 release build & zip packager
├── setup_and_install.py            # Windows installer / source builder (stdlib only)
├── .gitignore
└── README.md
```

## Windows x64 (Automated GitHub Actions)

Pushes to `main` (touching `app/**`, `scripts/build_windows.ps1`, `setup_and_install.py`, or the workflow) and manual `workflow_dispatch` runs build `mediastudio-windows-x64.zip` (bundling `yt-dlp.exe`, `ffmpeg.exe`, and `ffprobe.exe`) and upload `MediaStudio-Windows-x64` and `setup-windows` artifacts.

To install from a downloaded artifact or build locally on Windows:

```powershell
python setup_and_install.py
```

## Mobile Release Build (macOS)

```bash
./scripts/build_releases.sh
```
