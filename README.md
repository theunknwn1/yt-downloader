# MediaStudio | YouTube 1080p Downloader & Local Video Sanitizer

A fast, modular web application featuring a two-tab interface:
1. **YouTube Downloader:** Server-assisted maximum-FPS 1080p video extraction and FFmpeg audio merging (Normal & Safe Mode).
2. **Local Metadata Cleaner:** 100% client-side local video sanitizer powered by `mediabunny`—zero server uploads, direct-to-disk streaming, and RAM-safe for 40GB+ files.

---

## Folder Structure

```
yt-downloader/
├── deploy/
│   ├── backend/
│   │   └── app.py            # FastAPI backend (/api/info, /api/download, Safe Mode re-encode)
│   ├── frontend/
│   │   └── index.html        # Two-tab SPA: Tailwind CSS (CDN) + Vanilla JS + mediabunny ES module
│   ├── requirements.txt      # Python dependencies for deployment
│   └── render.yaml           # Render deployment configuration (rootDir: deploy)
├── local-run/
│   └── run.py                # Launcher script (checks dependencies, adds deploy/backend to sys.path, opens browser)
├── run.py                    # Root convenience launcher (forwards to local-run/run.py)
└── README.md
```

---

## Features

### Tab 1: YouTube Downloader
- **Auto-Fetch on Paste:** Automatically triggers stream inspection upon pasting any valid YouTube URL (including `/live/`, `/shorts/`, `youtu.be/`, and mobile links with `?si=` query params).
- **Dynamic Max FPS & Bitrate (Capped at 1080p):** Dynamically inspects all streams matching the highest available resolution capped at 1080p, selecting the highest available FPS first, then the highest video bitrate (`vbr`/`tbr`), paired with `bestaudio`.
- **Export Modes:**
  - **⚡ Normal Mode:** High-speed direct stream copy & merge via FFmpeg.
  - **🛡️ Safe Mode:** Single-pass FFmpeg re-encode (`-map_metadata -1 -map_chapters -1 -fflags +bitexact -c:v libx264 -c:a aac`) stripping all metadata, followed by immediate server cleanup in a `finally` block.

### Tab 2: Local Metadata Cleaner (100% Client-Side)
- **Zero Server Uploads:** Operates 100% locally in the browser via the `mediabunny` WebAssembly/JS engine. Not a single byte of video data leaves the user's machine.
- **Universal Container Support:** Drag and drop or browse `.mp4`, `.mov`, `.mkv`, and `.webm` files of any size.
- **Direct-to-Disk Streaming (Handles 40GB+ without RAM Crashes):**
  - **Desktop Chrome / Edge / Brave:** Uses the File System Access API (`window.showSaveFilePicker`) to stream remuxed output chunks directly to disk via `StreamTarget` with `fastStart: false`, keeping RAM usage tiny even for 10GB–40GB+ raw footage.
  - **Safari / Firefox / Mobile Fallback:** Automatically falls back to in-memory `BufferTarget` for standard browser download, with clear alerts for files exceeding ~1.5GB.
- **Metadata Stripping:** Configures `Conversion.init` with packet copy (`copy: { mode: 'preferred' }`) and empty metadata tags (`tags: {}`) to completely remove camera data, GPS coordinates, tracking tags, and chapters without re-encoding video/audio streams.
- **Real-Time Progress:** Displays interactive progress bar (`onProgress`) and confirmation badge upon completion.

---

## Quick Start

Run with the one-command launcher:
```bash
python3 run.py
```
Or directly from `local-run/`:
```bash
python3 local-run/run.py
```
Navigate between **YouTube Downloader** and **Local Metadata Cleaner** using the top tab switcher or deep links (`#downloader`, `#cleaner`).

---

## Deploy to Render

This repository is configured for one-click or automated deployment on Render using the included `render.yaml`.

- **Build Command:** `pip install -r requirements.txt`
- **Start Command:** `uvicorn backend.app:app --host 0.0.0.0 --port $PORT`

### YouTube Cookie Authentication (Recommended for Cloud Hosting)
Cloud hosting providers (like Render or AWS) often share datacenter IP ranges that YouTube may throttle or challenge with anti-bot checks (`Failed to extract any player response`).

To ensure uninterrupted downloads on Render:
1. Export your browser cookies in Netscape format (e.g. using a browser extension like *Get cookies.txt LOCALLY* while signed in to YouTube).
2. In your Render dashboard, navigate to **Environment** -> **Secret Files**.
3. Add a secret file:
   - **Path:** `/etc/secrets/cookies.txt`
   - **Contents:** Paste the contents of your exported `cookies.txt`.
4. The backend automatically discovers `/etc/secrets/cookies.txt` (or local `cookies.txt`) and attaches it to all `yt-dlp` requests.
