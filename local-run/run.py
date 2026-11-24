#!/usr/bin/env python3
"""
YouTube Video Downloader - Launcher Script (local-run/run.py)
Checks dependencies, adds ../backend to sys.path, starts Uvicorn for app:app,
and opens the web browser once the server is listening.
"""

import sys
import os
import shutil
import subprocess
import socket
import threading
import time
import webbrowser
from pathlib import Path

# Resolve directory paths relative to this script
SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parent
BACKEND_DIR = PROJECT_ROOT / "deploy" / "backend"
if not BACKEND_DIR.exists():
    BACKEND_DIR = PROJECT_ROOT / "backend"

# Add deploy/backend to sys.path so app:app can be imported from anywhere
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))


def check_and_install_dependencies():
    """Verify that required python dependencies are installed, auto-install if missing."""
    dependencies = [
        ("fastapi", "fastapi"),
        ("uvicorn", "uvicorn"),
        ("yt_dlp", "yt-dlp"),
    ]

    for module_name, pip_name in dependencies:
        try:
            __import__(module_name)
        except ImportError:
            print(f"📦 Dependency '{pip_name}' is missing. Installing automatically via pip...")
            try:
                subprocess.check_call([sys.executable, "-m", "pip", "install", pip_name])
                print(f"✅ Successfully installed '{pip_name}'.")
            except subprocess.CalledProcessError:
                print(f"❌ Failed to auto-install '{pip_name}'. Please run: pip install {pip_name}")
                sys.exit(1)

    # Check ffmpeg on system PATH
    ffmpeg_path = shutil.which("ffmpeg")
    if not ffmpeg_path:
        print("\n" + "=" * 68)
        print("⚠️  WARNING: FFmpeg is not found on your system PATH!")
        print("   FFmpeg is required to merge high-resolution (1080p) video and audio.")
        print("   Without FFmpeg, stream merging will fail.")
        print("\n   To install FFmpeg:")
        print("   - macOS (Homebrew):  brew install ffmpeg")
        print("   - Ubuntu / Debian:   sudo apt update && sudo apt install ffmpeg")
        print("   - Windows (winget):  winget install Gyan.FFmpeg")
        print("=" * 68 + "\n")
    else:
        print(f"✅ FFmpeg detected on PATH: {ffmpeg_path}")


def wait_and_open_browser(host: str, port: int, timeout: float = 12.0):
    """Wait until the HTTP server is listening on host:port, then open the browser."""
    target_url = f"http://{host}:{port}"
    start_time = time.time()
    opened = False

    while time.time() - start_time < timeout:
        try:
            with socket.create_connection((host, port), timeout=0.4):
                print(f"\n🚀 Server is live! Opening browser at {target_url} ...")
                webbrowser.open(target_url)
                opened = True
                break
        except (OSError, ConnectionRefusedError):
            time.sleep(0.25)

    if not opened:
        print(f"ℹ️  Server started. Please open {target_url} in your browser.")


def main():
    print("=" * 55)
    print("  YouTube 1080p Downloader - Launcher")
    print("=" * 55)

    # 1. Dependency Check
    check_and_install_dependencies()

    host = "127.0.0.1"
    port = 8000
    app_target = "app:app"

    # Set working directory to backend folder
    os.chdir(BACKEND_DIR)

    # 2. Schedule Browser Launch in background thread once server starts listening
    browser_thread = threading.Thread(
        target=wait_and_open_browser,
        args=(host, port),
        daemon=True
    )
    browser_thread.start()

    # 3. Server Launch & Clean Exit Handling
    print(f"\n✨ Starting Uvicorn server on http://{host}:{port} (Press Ctrl+C to stop)...")
    
    import uvicorn
    try:
        uvicorn.run(
            app_target,
            host=host,
            port=port,
            log_level="info",
            access_log=True,
            reload=False
        )
    except KeyboardInterrupt:
        print("\n" + "-" * 55)
        print("🛑 Received shutdown signal (Ctrl+C).")
        print("👋 YouTube Downloader server stopped cleanly. Goodbye!")
        print("-" * 55)
        sys.exit(0)


if __name__ == "__main__":
    main()
