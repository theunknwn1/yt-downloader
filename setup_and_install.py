#!/usr/bin/env python3
"""MediaStudio Windows installer and source builder.

This file uses only the Python standard library. It works with a stock
Python 3.8+ installation and does not need pip or any third-party package.

Typical use from the repository root:

    python setup_and_install.py

What it does:
  1. If mediastudio-windows-x64.zip is next to this file, install it.
  2. Otherwise, if app\\pubspec.yaml is present, build the app with Flutter
     and then install it.
  3. Building needs the Flutter SDK and Visual Studio 2022 with the
     "Desktop development with C++" workload. Pass --bootstrap to let this
     script download Flutter and install the VS Build Tools automatically.

Options:
  --build       Force a build from source before installing.
  --install     Only install an existing zip; never build.
  --bootstrap   Download/install missing Flutter and VS Build Tools.
  --no-launch   Do not start the app after installation.
"""

import argparse
import ctypes
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path
from urllib.parse import urljoin

APP_NAME = "MediaStudio"
INSTALL_DIR = (
    Path(os.environ.get("LOCALAPPDATA", Path.home() / "AppData/Local"))
    / "Programs"
    / APP_NAME
)
YTDLP_URL = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe"
FFMPEG_ZIP_URL = "https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip"
VCREDIST_URL = "https://aka.ms/vs/17/release/vc_redist.x64.exe"
FLUTTER_RELEASES_URL = (
    "https://storage.googleapis.com/flutter_infra_release/releases/"
    "releases_windows.json"
)
FLUTTER_RELEASES_BASE = (
    "https://storage.googleapis.com/flutter_infra_release/releases/"
)
VS_BUILDTOOLS_URL = "https://aka.ms/vs/17/release/vs_buildtools.exe"


def log(msg: str) -> None:
    print(f"[MediaStudio Setup] {msg}", flush=True)


def is_admin() -> bool:
    if os.name != "nt":
        return False
    try:
        return ctypes.windll.shell32.IsUserAnAdmin() != 0
    except Exception:
        return False


def download(url: str, dest: Path, expected_sha256: str = None) -> Path:
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    partial = dest.with_suffix(dest.suffix + ".part")

    def report(blocks: int, block_size: int, total: int) -> None:
        if total > 0:
            done = min(blocks * block_size, total)
            pct = done * 100 // total
            print(
                f"\r  {pct:3d}%  {done / 1048576:7.1f} / "
                f"{total / 1048576:7.1f} MB",
                end="",
                flush=True,
            )

    log(f"Downloading {url}")
    urllib.request.urlretrieve(url, partial, reporthook=report)
    print()

    if expected_sha256:
        digest = hashlib.sha256()
        with open(partial, "rb") as src:
            for chunk in iter(lambda: src.read(1024 * 1024), b""):
                digest.update(chunk)
        if digest.hexdigest().lower() != expected_sha256.lower():
            partial.unlink()
            raise RuntimeError("Downloaded file failed SHA-256 verification.")

    if dest.exists():
        dest.unlink()
    partial.rename(dest)
    return dest


def clear_motw(folder: Path) -> None:
    """Remove Windows Mark-of-the-Web Zone.Identifier streams so DLLs load."""
    for item in folder.rglob("*"):
        if not item.is_file():
            continue
        try:
            os.remove(f"{item}:Zone.Identifier")
        except OSError:
            pass


def ensure_vcredist() -> None:
    sys32 = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32"
    if (sys32 / "vcruntime140.dll").exists() and (sys32 / "msvcp140.dll").exists():
        log("Visual C++ 2015-2022 x64 runtime already present.")
        return

    if not is_admin():
        log(
            "Warning: VC++ runtime is missing and this script is not elevated. "
            "If the app does not start, re-run as Administrator."
        )

    log("Installing Visual C++ 2015-2022 x64 Redistributable...")
    with tempfile.TemporaryDirectory() as tmp:
        installer = Path(tmp) / "vc_redist.x64.exe"
        urllib.request.urlretrieve(VCREDIST_URL, installer)
        code = subprocess.run(
            [str(installer), "/install", "/quiet", "/norestart"],
            check=False,
        ).returncode
        if code not in (0, 1638, 3010):
            log(f"Warning: VC++ installer exited with code {code}.")


def find_app_root(script_dir: Path):
    for candidate in (
        script_dir,
        script_dir.parent,
        script_dir.parent.parent,
        script_dir.parent.parent.parent,
    ):
        if (candidate / "app" / "pubspec.yaml").is_file():
            return candidate
    return None


def find_build_script(app_root: Path, script_dir: Path):
    candidates = [
        app_root / "scripts" / "build_windows.ps1",
        script_dir / "build_windows.ps1",
        app_root / "releases" / "MediaStudio-Windows-x64" / "build_windows.ps1",
        app_root / "build_windows.ps1",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    return None


def find_payload(script_dir: Path):
    preferred = script_dir / "mediastudio-windows-x64.zip"
    if preferred.is_file():
        return preferred
    zips = sorted(script_dir.glob("*windows*x64*.zip"))
    zips += sorted(script_dir.glob("*.zip"))
    for archive in zips:
        if archive.is_file():
            return archive
    release_dir = script_dir / "Release"
    if release_dir.is_dir():
        return release_dir
    return None


def find_flutter(app_root: Path):
    for name in ("flutter.bat", "flutter"):
        found = shutil.which(name)
        if found:
            return Path(found)

    candidates = [
        Path(os.environ.get("LOCALAPPDATA", "")) / "flutter" / "bin" / "flutter.bat",
        Path(os.environ.get("USERPROFILE", "")) / "flutter" / "bin" / "flutter.bat",
        Path(r"C:\flutter\bin\flutter.bat"),
        Path(r"C:\src\flutter\bin\flutter.bat"),
    ]
    if app_root is not None:
        candidates.append(app_root / "flutter" / "bin" / "flutter.bat")
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    return None


def find_vswhere():
    roots = [
        Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")),
        Path(os.environ.get("ProgramFiles", r"C:\Program Files")),
    ]
    for root in roots:
        candidate = root / "Microsoft Visual Studio" / "Installer" / "vswhere.exe"
        if candidate.is_file():
            return candidate
    return None


def has_vc_tools() -> bool:
    vswhere = find_vswhere()
    if vswhere is None:
        return False
    try:
        result = subprocess.run(
            [
                str(vswhere),
                "-products",
                "*",
                "-requires",
                "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
                "-property",
                "installationPath",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        return bool(result.stdout.strip())
    except Exception:
        return False


def bootstrap_flutter(app_root: Path):
    log("Flutter not found; downloading the current stable Windows SDK...")
    with urllib.request.urlopen(FLUTTER_RELEASES_URL, timeout=60) as response:
        data = json.load(response)

    current = data.get("current_release", {}).get("stable")
    release = next(
        (item for item in data.get("releases", []) if item.get("hash") == current),
        None,
    )
    if release is None:
        raise RuntimeError("Could not resolve the current stable Flutter release.")

    archive_url = urljoin(FLUTTER_RELEASES_BASE, release["archive"])
    target_root = Path(
        os.environ.get("LOCALAPPDATA", Path.home() / "AppData/Local")
    )
    archive_path = target_root / "flutter-stable.zip"
    download(archive_url, archive_path, release.get("sha256"))

    log(f"Extracting Flutter into {target_root}...")
    with zipfile.ZipFile(archive_path, "r") as archive:
        archive.extractall(target_root)
    archive_path.unlink()

    flutter_bat = target_root / "flutter" / "bin" / "flutter.bat"
    if not flutter_bat.is_file():
        raise RuntimeError("Flutter extraction did not produce bin\\flutter.bat.")
    log(f"Flutter ready: {flutter_bat}")
    return flutter_bat


def bootstrap_vs() -> None:
    if not is_admin():
        raise RuntimeError(
            "Installing Visual Studio Build Tools requires administrator rights. "
            "Re-run this script as Administrator, or install VS 2022 Build Tools "
            'with the "Desktop development with C++" workload manually.'
        )

    log("Downloading Visual Studio 2022 Build Tools bootstrapper...")
    with tempfile.TemporaryDirectory() as tmp:
        installer = Path(tmp) / "vs_buildtools.exe"
        download(VS_BUILDTOOLS_URL, installer)
        install_dir = (
            Path(os.environ.get("ProgramFiles", r"C:\Program Files"))
            / "Microsoft Visual Studio"
            / "2022"
            / "BuildTools"
        )
        log(
            "Installing Visual Studio C++ build tools. This can take "
            "10-30+ minutes and several GB..."
        )
        code = subprocess.run(
            [
                str(installer),
                "--quiet",
                "--wait",
                "--norestart",
                "--nocache",
                "--installPath",
                str(install_dir),
                "--add",
                "Microsoft.VisualStudio.Workload.VCTools",
                "--includeRecommended",
            ],
            check=False,
        ).returncode
        if code not in (0, 3010):
            raise RuntimeError(f"VS Build Tools installer exited with code {code}.")
        if code == 3010:
            log("A reboot may be required before the build can run.")


def ensure_prereqs(app_root: Path, bootstrap: bool):
    flutter_bat = find_flutter(app_root)
    if flutter_bat is None and bootstrap:
        flutter_bat = bootstrap_flutter(app_root)
    if flutter_bat is None:
        log("ERROR: Flutter SDK was not found.")
        log("  Install Flutter: https://docs.flutter.dev/get-started/install/windows")
        log("  Or re-run with --bootstrap to download it automatically.")
        return None

    if not has_vc_tools():
        if bootstrap:
            bootstrap_vs()
        if not has_vc_tools():
            log("ERROR: Visual Studio C++ build tools were not found.")
            log('  Install VS 2022 Build Tools with "Desktop development with C++":')
            log("  https://visualstudio.microsoft.com/visual-cpp-build-tools/")
            log("  Or re-run as Administrator with --bootstrap.")
            return None

    return flutter_bat


def build_app(app_root: Path, script_dir: Path, flutter_bat: Path) -> None:
    build_script = find_build_script(app_root, script_dir)
    if build_script is None:
        raise FileNotFoundError("build_windows.ps1 was not found in the package.")

    env = os.environ.copy()
    env["PATH"] = str(Path(flutter_bat).parent) + os.pathsep + env.get("PATH", "")
    log(f"Building with {build_script} ...")
    subprocess.run(
        [
            "powershell",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            str(build_script),
        ],
        cwd=str(app_root),
        env=env,
        check=True,
    )


def install_app_files(script_dir: Path) -> Path:
    payload = find_payload(script_dir)
    if payload is None:
        raise FileNotFoundError(
            "No Windows build zip or 'Release' folder found next to "
            f"{Path(__file__).name}."
        )

    if INSTALL_DIR.exists():
        log(f"Cleaning previous install at {INSTALL_DIR}...")
        shutil.rmtree(INSTALL_DIR, ignore_errors=True)
    INSTALL_DIR.mkdir(parents=True, exist_ok=True)

    if payload.is_dir():
        log(f"Copying {payload} -> {INSTALL_DIR}...")
        for child in payload.iterdir():
            target = INSTALL_DIR / child.name
            if child.is_dir():
                shutil.copytree(child, target)
            else:
                shutil.copy2(child, target)
    else:
        log(f"Extracting {payload.name} -> {INSTALL_DIR}...")
        with zipfile.ZipFile(payload, "r") as archive:
            archive.extractall(INSTALL_DIR)
        entries = list(INSTALL_DIR.iterdir())
        if (
            len(entries) == 1
            and entries[0].is_dir()
            and not (INSTALL_DIR / "flutter_windows.dll").exists()
        ):
            nested = entries[0]
            for child in nested.iterdir():
                shutil.move(str(child), str(INSTALL_DIR / child.name))
            nested.rmdir()

    clear_motw(INSTALL_DIR)

    exes = list(INSTALL_DIR.glob("*.exe"))
    app_exes = [
        exe
        for exe in exes
        if exe.name.lower() not in {"yt-dlp.exe", "ffmpeg.exe", "ffprobe.exe"}
    ]
    if not app_exes:
        raise FileNotFoundError(f"No MediaStudio .exe found inside {INSTALL_DIR}.")
    return app_exes[0]


def ensure_cli_binaries(target_dir: Path) -> None:
    ytdlp_dst = target_dir / "yt-dlp.exe"
    if not ytdlp_dst.exists():
        log("Downloading latest yt-dlp.exe into app folder...")
        urllib.request.urlretrieve(YTDLP_URL, ytdlp_dst)
    else:
        log("yt-dlp.exe already bundled.")

    ffmpeg_dst = target_dir / "ffmpeg.exe"
    ffprobe_dst = target_dir / "ffprobe.exe"
    if ffmpeg_dst.exists() and ffprobe_dst.exists():
        log("ffmpeg.exe / ffprobe.exe already bundled.")
    else:
        log("Downloading ffmpeg essentials (~80 MB)...")
        with tempfile.TemporaryDirectory() as tmp:
            ff_zip = Path(tmp) / "ffmpeg.zip"
            urllib.request.urlretrieve(FFMPEG_ZIP_URL, ff_zip)
            with zipfile.ZipFile(ff_zip, "r") as archive:
                for member in archive.namelist():
                    lower = member.lower()
                    for name in ("ffmpeg.exe", "ffprobe.exe"):
                        dst = target_dir / name
                        if lower.endswith(f"/bin/{name}") and not dst.exists():
                            with archive.open(member) as src, open(dst, "wb") as out:
                                shutil.copyfileobj(src, out)
        if not ffmpeg_dst.exists():
            raise RuntimeError("Failed to extract ffmpeg.exe from downloaded archive.")


def ps_quote(value) -> str:
    return "'" + str(value).replace("'", "''") + "'"


def create_shortcuts(exe_path: Path) -> None:
    desktop = (
        Path(os.environ.get("USERPROFILE", Path.home()))
        / "Desktop"
        / f"{APP_NAME}.lnk"
    )
    start_menu = (
        Path(os.environ.get("APPDATA", Path.home() / "AppData/Roaming"))
        / "Microsoft/Windows/Start Menu/Programs"
        / f"{APP_NAME}.lnk"
    )
    ps_script = (
        "$ws = New-Object -ComObject WScript.Shell; "
        f"foreach ($lnk in @({ps_quote(desktop)}, {ps_quote(start_menu)})) {{ "
        "$s = $ws.CreateShortcut($lnk); "
        f"$s.TargetPath = {ps_quote(exe_path)}; "
        f"$s.WorkingDirectory = {ps_quote(exe_path.parent)}; "
        "$s.Save() }"
    )
    subprocess.run(
        ["powershell", "-NoProfile", "-Command", ps_script],
        check=False,
    )
    log(f"Created Desktop & Start Menu shortcuts -> {exe_path}")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Install MediaStudio for Windows, building from source if needed."
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--build",
        action="store_true",
        help="Build from source before installing.",
    )
    mode.add_argument(
        "--install",
        action="store_true",
        help="Install an existing zip; never build.",
    )
    parser.add_argument(
        "--bootstrap",
        action="store_true",
        help="Download/install missing Flutter and Visual Studio Build Tools.",
    )
    parser.add_argument(
        "--no-launch",
        action="store_true",
        help="Do not start the app after installation.",
    )
    args = parser.parse_args()

    if os.name != "nt":
        sys.exit("Error: Run setup_and_install.py on your Windows PC.")

    arch = platform.machine().lower()
    if arch not in {"amd64", "x86_64"}:
        log(
            f"Warning: Detected CPU architecture '{arch}'; this package "
            "targets Windows x64 (x86_64)."
        )

    script_dir = Path(__file__).resolve().parent
    app_root = find_app_root(script_dir)
    payload = find_payload(script_dir)

    if args.install and payload is None:
        sys.exit(
            "Error: No Windows build zip found next to setup_and_install.py."
        )

    try:
        if args.build or payload is None:
            if app_root is None:
                sys.exit(
                    "Error: app\\pubspec.yaml was not found; cannot build from source."
                )
            flutter_bat = ensure_prereqs(app_root, args.bootstrap)
            if flutter_bat is None:
                sys.exit(1)
            build_app(app_root, script_dir, flutter_bat)
            payload = find_payload(script_dir)
            if payload is None:
                sys.exit("Error: build finished but no Windows zip was produced.")

        ensure_vcredist()
        exe_path = install_app_files(script_dir)
        ensure_cli_binaries(exe_path.parent)
        create_shortcuts(exe_path)

        log(f"Setup complete: {exe_path}")
        if not args.no_launch:
            log("Launching MediaStudio...")
            subprocess.Popen([str(exe_path)], cwd=str(exe_path.parent))
    except Exception as exc:
        log(f"ERROR: {exc}")
        sys.exit(1)


if __name__ == "__main__":
    main()
