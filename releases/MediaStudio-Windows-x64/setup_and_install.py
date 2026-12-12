import os
import platform
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

APP_NAME = "MediaStudio"
INSTALL_DIR = (
    Path(os.environ.get("LOCALAPPDATA", Path.home() / "AppData/Local"))
    / "Programs"
    / APP_NAME
)
YTDLP_URL = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe"
FFMPEG_ZIP_URL = "https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip"
VCREDIST_URL = "https://aka.ms/vs/17/release/vc_redist.x64.exe"


def log(msg: str) -> None:
    print(f"[MediaStudio Setup] {msg}", flush=True)


def clear_motw(folder: Path) -> None:
    """Remove Windows Mark-of-the-Web Zone.Identifier streams so DLLs load cleanly."""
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

    log("Installing Visual C++ 2015-2022 x64 Redistributable...")
    with tempfile.TemporaryDirectory() as tmp:
        installer = Path(tmp) / "vc_redist.x64.exe"
        urllib.request.urlretrieve(VCREDIST_URL, installer)
        subprocess.run(
            [str(installer), "/install", "/quiet", "/norestart"],
            check=False,
        )


def install_app_files(script_dir: Path) -> Path:
    if INSTALL_DIR.exists():
        log(f"Cleaning previous install at {INSTALL_DIR}...")
        shutil.rmtree(INSTALL_DIR, ignore_errors=True)
    INSTALL_DIR.mkdir(parents=True, exist_ok=True)

    zip_candidates = sorted(script_dir.glob("*windows*x64*.zip")) + sorted(
        script_dir.glob("*.zip")
    )
    release_dir = script_dir / "Release"

    if zip_candidates:
        archive = zip_candidates[0]
        log(f"Extracting {archive.name} -> {INSTALL_DIR}...")
        with zipfile.ZipFile(archive, "r") as zf:
            zf.extractall(INSTALL_DIR)
        # Flatten if the zip contained a single top-level directory.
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
    elif release_dir.is_dir():
        log(f"Copying {release_dir} -> {INSTALL_DIR}...")
        shutil.copytree(release_dir, INSTALL_DIR, dirs_exist_ok=True)
    else:
        raise FileNotFoundError(
            "No Windows build zip or 'Release' folder found next to "
            f"{Path(__file__).name}."
        )

    clear_motw(INSTALL_DIR)

    exes = list(INSTALL_DIR.glob("*.exe"))
    app_exes = [
        e
        for e in exes
        if e.name.lower() not in {"yt-dlp.exe", "ffmpeg.exe", "ffprobe.exe"}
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
            with zipfile.ZipFile(ff_zip, "r") as zf:
                for member in zf.namelist():
                    lower = member.lower()
                    for name in ("ffmpeg.exe", "ffprobe.exe"):
                        dst = target_dir / name
                        if lower.endswith(f"/bin/{name}") and not dst.exists():
                            with zf.open(member) as src, open(dst, "wb") as out:
                                shutil.copyfileobj(src, out)
        if not ffmpeg_dst.exists():
            raise RuntimeError("Failed to extract ffmpeg.exe from downloaded archive.")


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
        f"foreach ($lnk in @('{desktop}', '{start_menu}')) {{ "
        "$s = $ws.CreateShortcut($lnk); "
        f"$s.TargetPath = '{exe_path}'; "
        f"$s.WorkingDirectory = '{exe_path.parent}'; "
        "$s.Save() }"
    )
    subprocess.run(
        ["powershell", "-NoProfile", "-Command", ps_script],
        check=False,
    )
    log(f"Created Desktop & Start Menu shortcuts -> {exe_path}")


def main() -> None:
    if os.name != "nt":
        sys.exit("Error: Run setup_and_install.py on your Windows laptop.")

    arch = platform.machine().lower()
    if arch not in {"amd64", "x86_64"}:
        log(
            f"Warning: Detected CPU architecture '{arch}'; this package "
            "targets Windows x64 (x86_64)."
        )

    script_dir = Path(__file__).resolve().parent
    ensure_vcredist()
    exe_path = install_app_files(script_dir)
    ensure_cli_binaries(exe_path.parent)
    create_shortcuts(exe_path)

    log(f"Setup complete! Launching {exe_path.name}...")
    subprocess.Popen([str(exe_path)], cwd=str(exe_path.parent))


if __name__ == "__main__":
    main()
