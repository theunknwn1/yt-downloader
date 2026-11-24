"""
YouTube Video Downloader - FastAPI Backend
Handles stream inspection (/api/info) and download/merge (/api/download).
Serves frontend from ../frontend/index.html using relative pathlib.Path.
"""

import os
import re
import sys
import shutil
import logging
import tempfile
import subprocess
import urllib.parse
from pathlib import Path
from typing import Optional, Tuple

from fastapi import FastAPI, HTTPException, Query, BackgroundTasks
from fastapi.responses import FileResponse, JSONResponse, StreamingResponse
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
import yt_dlp

# Configure logging
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s"
)
logger = logging.getLogger("yt-downloader-backend")

# Resolve paths relative to this file's location so execution works from any cwd (e.g. Render)
BACKEND_DIR = Path(__file__).resolve().parent
DEPLOY_DIR = BACKEND_DIR.parent
REPO_ROOT = DEPLOY_DIR.parent
INDEX_HTML = DEPLOY_DIR / "frontend" / "index.html"

app = FastAPI(
    title="YouTube 1080p Video Downloader API",
    description="Backend service with dynamic max-FPS/bitrate 1080p stream selection and FFmpeg merging.",
    version="2.0.0"
)

# Enable CORS middleware
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Robust YouTube regex for standard, short, embed, shorts, live, and mobile URLs with query parameters
YOUTUBE_REGEX = re.compile(
    r"^(https?://)?(www\.|m\.)?(youtube\.com/(watch\?(?:.*&)?v=|shorts/|live/|embed/|v/)|youtu\.be/)([\w-]{11})(?:[?&].*)?$",
    re.IGNORECASE
)


class InfoRequest(BaseModel):
    url: str


def check_ffmpeg() -> bool:
    """Check if ffmpeg executable is available on the system PATH."""
    return shutil.which("ffmpeg") is not None


def sanitize_filename(filename: str) -> str:
    """Sanitize video title for safe filesystem and HTTP header usage."""
    cleaned = re.sub(r'[\\/*?:"<>|]', "", filename).strip()
    cleaned = re.sub(r"\s+", " ", cleaned)
    return cleaned if cleaned else "youtube_video"


def format_duration(seconds: Optional[int]) -> str:
    """Format duration in seconds to MM:SS or HH:MM:SS."""
    if not seconds or seconds < 0:
        return "Unknown"
    h = seconds // 3600
    m = (seconds % 3600) // 60
    s = seconds % 60
    if h > 0:
        return f"{h}:{m:02d}:{s:02d}"
    return f"{m:02d}:{s:02d}"


def format_views(views: Optional[int]) -> str:
    """Format view count into a human-readable string (e.g. 1.2M views)."""
    if not views:
        return ""
    if views >= 1_000_000_000:
        return f"{views / 1_000_000_000:.1f}B views"
    if views >= 1_000_000:
        return f"{views / 1_000_000:.1f}M views"
    if views >= 1_000:
        return f"{views / 1_000:.1f}K views"
    return f"{views} views"


def format_bitrate(kbps: Optional[float]) -> str:
    """Format bitrate into Mbps or kbps."""
    if not kbps or kbps <= 0:
        return "N/A"
    if kbps >= 1000:
        return f"{kbps / 1000:.1f} Mbps"
    return f"{int(kbps)} kbps"


def cleanup_temp_dir(dir_path: str):
    """Safely remove a temporary directory and its contents."""
    try:
        if os.path.exists(dir_path):
            shutil.rmtree(dir_path, ignore_errors=True)
            logger.info(f"Cleaned up temporary directory: {dir_path}")
    except Exception as e:
        logger.warning(f"Error while cleaning up {dir_path}: {e}")


def find_cookie_file() -> Optional[str]:
    """
    Search for a valid cookies.txt file across common deployment and local locations:
    1. Environment variable COOKIES_FILE
    2. Render secret file path: /etc/secrets/cookies.txt
    3. Working directory: ./cookies.txt
    4. Deploy directory: DEPLOY_DIR / cookies.txt
    5. Repository root: REPO_ROOT / cookies.txt
    6. Backend directory: BACKEND_DIR / cookies.txt
    """
    env_cookie = os.environ.get("COOKIES_FILE")
    candidates = [
        Path(env_cookie) if env_cookie else None,
        Path("/etc/secrets/cookies.txt"),
        Path.cwd() / "cookies.txt",
        DEPLOY_DIR / "cookies.txt",
        REPO_ROOT / "cookies.txt",
        BACKEND_DIR / "cookies.txt",
    ]
    for candidate in candidates:
        if candidate and candidate.is_file() and candidate.stat().st_size > 0:
            logger.info(f"Using cookies file: {candidate}")
            return str(candidate.resolve())
    return None


def get_ydl_base_opts() -> dict:
    """Return common base options for yt-dlp with anti-bot, player client, and cookie support."""
    opts = {
        "quiet": True,
        "no_warnings": True,
        "noplaylist": True,
        "extractor_args": {
            "youtube": {
                "player_client": ["mweb", "ios", "web"]
            }
        },
        "http_headers": {
            "User-Agent": (
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                "AppleWebKit/537.36 (KHTML, like Gecko) "
                "Chrome/131.0.0.0 Safari/537.36"
            ),
            "Accept-Language": "en-US,en;q=0.9",
        },
    }

    cookie_path = find_cookie_file()
    if cookie_path:
        opts["cookiefile"] = cookie_path
        logger.info(f"Attached cookiefile to yt-dlp options: {cookie_path}")

    node_path = shutil.which("node")
    if node_path:
        opts["js_runtimes"] = {"node": {}}
        opts["remote_components"] = ["ejs:github"]

    return opts


def clean_error_message(msg: str) -> str:
    """Clean technical prefixes from yt-dlp error messages for user presentation."""
    msg = re.sub(r"^ERROR:\s*(\[[^\]]+\]\s*)?", "", msg).strip()
    return msg


def select_best_stream(formats: list) -> Tuple[dict, Optional[dict]]:
    """
    Enforce Strict Stream Selection Rule:
    1. Resolution: Cap/target 1080p (height <= 1080 as the default max resolution,
       falling back to the highest available if under 1080p).
    2. FPS & Bitrate: Do NOT hardcode or set any default cap for FPS or bitrate.
       Programmatically inspect all video formats matching the selected resolution (e.g. 1080p)
       and pick the exact format_id with the highest available fps first,
       and among those, the highest available video bitrate (vbr or tbr).
    3. Pair with best audio stream (bestaudio).
    """
    # Filter for formats containing video streams (vcodec != 'none')
    video_formats = [
        f for f in formats
        if f.get("vcodec") and f.get("vcodec") != "none"
    ]
    if not video_formats:
        raise HTTPException(status_code=404, detail="No video streams found for this video.")

    def get_effective_height(f: dict) -> int:
        """Return vertical resolution, handling vertical shorts appropriately."""
        h = f.get("height") or 0
        w = f.get("width") or 0
        if h > 0 and w > 0:
            # If vertical video (shorts), effective resolution rank is min(width, height)
            return min(h, w) if w < h else h
        return h

    # 1. Target resolution: Cap at 1080p (height <= 1080).
    # If formats <= 1080p exist, select the highest available height <= 1080p.
    # Otherwise, fallback to the highest available resolution overall.
    candidates_under_1080 = [f for f in video_formats if 0 < get_effective_height(f) <= 1080]
    if candidates_under_1080:
        target_height = max(get_effective_height(f) for f in candidates_under_1080)
        matching_res_formats = [f for f in candidates_under_1080 if get_effective_height(f) == target_height]
    else:
        # If no streams with height <= 1080 have height specified, or all > 1080p
        target_height = max((get_effective_height(f) for f in video_formats), default=0)
        if target_height > 0:
            matching_res_formats = [f for f in video_formats if get_effective_height(f) == target_height]
        else:
            matching_res_formats = video_formats

    if not matching_res_formats:
        matching_res_formats = video_formats

    # 2. Dynamic Max FPS & Bitrate Selection:
    # Programmatically inspect all formats matching target_height.
    # Pick the format with highest available fps first, then highest available bitrate.
    def dynamic_stream_key(f: dict):
        fps = float(f.get("fps") or 0.0)
        bitrate = float(f.get("vbr") or f.get("tbr") or 0.0)
        # H.264 / avc1 preference for universal hardware MP4 container compatibility when tie-breaking
        is_h264 = 1 if "avc" in (f.get("vcodec") or "").lower() else 0
        return (fps, bitrate, is_h264)

    best_video = max(matching_res_formats, key=dynamic_stream_key)

    # 3. Pair with best audio stream
    audio_candidates = [
        f for f in formats
        if (not f.get("vcodec") or f.get("vcodec") == "none") and f.get("acodec") and f.get("acodec") != "none"
    ]
    best_audio = None
    if audio_candidates:
        best_audio = max(
            audio_candidates,
            key=lambda f: float(f.get("abr") or f.get("tbr") or 0.0)
        )

    return best_video, best_audio


def extract_video_info(url: str) -> dict:
    """Extract YouTube video metadata and apply dynamic stream selection."""
    opts = get_ydl_base_opts()
    opts["skip_download"] = True

    try:
        with yt_dlp.YoutubeDL(opts) as ydl:
            info = ydl.extract_info(url, download=False)
    except yt_dlp.utils.DownloadError as e:
        err_msg = str(e)
        logger.error(f"yt-dlp DownloadError for {url}: {err_msg}")
        if "confirm your age" in err_msg.lower() or "age-restricted" in err_msg.lower():
            raise HTTPException(
                status_code=403,
                detail="This video is age-restricted and requires YouTube login."
            )
        if "private video" in err_msg.lower():
            raise HTTPException(
                status_code=403,
                detail="This video is private and cannot be accessed."
            )
        if "unavailable" in err_msg.lower() or "does not exist" in err_msg.lower():
            raise HTTPException(
                status_code=404,
                detail="This YouTube video is unavailable or has been removed."
            )
        raise HTTPException(
            status_code=400,
            detail=f"Unable to fetch video: {clean_error_message(err_msg)}"
        )
    except Exception as e:
        logger.exception(f"Unexpected extraction error for {url}: {e}")
        raise HTTPException(status_code=500, detail=f"Unexpected error: {str(e)}")

    if not info:
        raise HTTPException(status_code=404, detail="No video data could be retrieved.")

    if info.get("is_live"):
        raise HTTPException(
            status_code=400,
            detail="Live streams cannot be downloaded until the stream has ended."
        )

    formats = info.get("formats", [])
    if not formats:
        raise HTTPException(status_code=404, detail="No downloadable streams found for this video.")

    # Apply strict stream selection rule
    best_video, best_audio = select_best_stream(formats)

    v_height = best_video.get("height")
    resolution_label = f"{v_height}p" if v_height else (best_video.get("resolution") or "1080p")
    fps_val = best_video.get("fps") or 30
    fps_label = f"{round(fps_val)}fps"
    bitrate_val = best_video.get("vbr") or best_video.get("tbr") or 0
    bitrate_label = format_bitrate(bitrate_val)

    video_format_id = best_video.get("format_id", "")
    audio_format_id = best_audio.get("format_id", "bestaudio") if best_audio else "bestaudio"
    combined_format_id = f"{video_format_id}+bestaudio"

    # Approximate file size
    duration_sec = info.get("duration") or 0
    total_bitrate = (bitrate_val or 0) + (best_audio.get("abr") if best_audio else 128 or 0)
    filesize_approx = ""
    if duration_sec and total_bitrate:
        approx_bytes = (total_bitrate * 1000 / 8) * duration_sec
        if approx_bytes >= 1024 * 1024 * 1024:
            filesize_approx = f"~{approx_bytes / (1024 ** 3):.1f} GB"
        else:
            filesize_approx = f"~{approx_bytes / (1024 ** 2):.1f} MB"

    return {
        "id": info.get("id"),
        "title": info.get("title", "YouTube Video"),
        "author": info.get("uploader") or info.get("channel") or "YouTube Creator",
        "thumbnail": info.get("thumbnail") or f"https://img.youtube.com/vi/{info.get('id')}/maxresdefault.jpg",
        "duration_seconds": duration_sec,
        "duration_formatted": format_duration(duration_sec),
        "views_formatted": format_views(info.get("view_count")),
        "resolution": resolution_label,
        "fps": fps_label,
        "fps_raw": fps_val,
        "bitrate": bitrate_label,
        "bitrate_raw": bitrate_val,
        "video_format_id": video_format_id,
        "audio_format_id": audio_format_id,
        "format_id": combined_format_id,
        "filesize_approx": filesize_approx,
        "webpage_url": info.get("webpage_url", url),
    }


@app.get("/", response_class=FileResponse)
async def serve_index():
    """Serve frontend index.html using relative pathlib.Path to prevent path breaks."""
    if not INDEX_HTML.exists():
        raise HTTPException(
            status_code=404,
            detail=f"index.html not found at expected path: {INDEX_HTML}"
        )
    return FileResponse(INDEX_HTML, media_type="text/html")


@app.get("/api/health")
async def health_check():
    """Return health status including FFmpeg, cookie configuration, and environment details."""
    has_ffmpeg = check_ffmpeg()
    cookie_path = find_cookie_file()
    return {
        "status": "ok",
        "ffmpeg": has_ffmpeg,
        "ffmpeg_path": shutil.which("ffmpeg") if has_ffmpeg else None,
        "cookies_configured": bool(cookie_path),
        "cookies_source": "server_secret" if cookie_path and "/etc/secrets" in cookie_path else ("local_file" if cookie_path else None),
        "frontend_path": str(INDEX_HTML),
        "frontend_exists": INDEX_HTML.exists(),
        "python_version": sys.version.split()[0],
        "yt_dlp_version": getattr(yt_dlp.version, "__version__", "unknown")
    }


@app.post("/api/info")
async def get_video_info(request: InfoRequest):
    """
    Auto-fetch video metadata and dynamically select best 1080p stream:
    Highest available FPS, highest video bitrate, paired with bestaudio.
    """
    raw_url = request.url.strip()
    if not raw_url:
        raise HTTPException(status_code=400, detail="Please enter a YouTube video URL.")

    match = YOUTUBE_REGEX.search(raw_url)
    if not match:
        raise HTTPException(
            status_code=400,
            detail="Invalid YouTube URL. Please provide a standard link (e.g., https://www.youtube.com/watch?v=... or https://youtu.be/...)"
        )

    return extract_video_info(raw_url)


@app.get("/api/download")
async def download_video(
    url: str = Query(..., description="YouTube video URL"),
    format_id: Optional[str] = Query(None, description="Stream format selector (e.g. 312+bestaudio)"),
    mode: str = Query("normal", description="Export mode: 'normal' or 'safe'")
):
    """
    Download video with requested export mode:
    - mode=normal: Download and merge 1080p max-FPS/bitrate video with best audio as usual.
    - mode=safe: Download to raw.mp4, run single-pass FFmpeg re-encode with metadata stripped
      (-map_metadata -1, -map_chapters -1, -fflags +bitexact, -c:v libx264, -c:a aac) to final_safe.mp4,
      stream to user, and immediately wipe temp folder inside finally block.
    """
    if not check_ffmpeg():
        raise HTTPException(
            status_code=500,
            detail="FFmpeg is not installed or not found on system PATH. FFmpeg is required to merge video and audio streams."
        )

    clean_url = url.strip()
    if not YOUTUBE_REGEX.search(clean_url):
        raise HTTPException(status_code=400, detail="Invalid YouTube URL provided.")

    export_mode = mode.lower().strip() if mode else "normal"
    if export_mode not in ("normal", "safe"):
        export_mode = "normal"

    temp_dir = tempfile.mkdtemp(prefix="ytdl_")

    # In safe mode, write directly to raw.mp4 template
    if export_mode == "safe":
        outtmpl = os.path.join(temp_dir, "raw.%(ext)s")
    else:
        outtmpl = os.path.join(temp_dir, "%(title).100B [%(id)s].%(ext)s")

    # Format resolution: URL query string may decode '+' as space ' '; normalize back to '+'
    clean_format = format_id.strip().replace(" ", "+") if format_id else ""
    if clean_format:
        if "+" not in clean_format:
            stream_format = f"{clean_format}+bestaudio/bestvideo[height<=1080]+bestaudio/best"
        else:
            stream_format = f"{clean_format}/bestvideo[height<=1080]+bestaudio/best"
    else:
        stream_format = "bestvideo[height<=1080]+bestaudio/best[height<=1080]/best"

    ydl_opts = get_ydl_base_opts()
    ydl_opts.update({
        "format": stream_format,
        "merge_output_format": "mp4",
        "outtmpl": outtmpl,
    })

    try:
        logger.info(f"Downloading ({export_mode} mode) {clean_url} with format {stream_format} into {temp_dir}...")
        with yt_dlp.YoutubeDL(ydl_opts) as ydl:
            info = ydl.extract_info(clean_url, download=True)
            video_title = info.get("title", "youtube_video") if info else "youtube_video"
    except yt_dlp.utils.DownloadError as e:
        cleanup_temp_dir(temp_dir)
        err_msg = str(e)
        logger.error(f"Download failed for {clean_url}: {err_msg}")
        if "confirm your age" in err_msg.lower():
            raise HTTPException(status_code=403, detail="Video is age-restricted and requires YouTube login.")
        raise HTTPException(status_code=400, detail=f"Download failed: {clean_error_message(err_msg)}")
    except Exception as e:
        cleanup_temp_dir(temp_dir)
        logger.exception(f"Unexpected download error: {e}")
        raise HTTPException(status_code=500, detail=f"Download failed: {str(e)}")

    safe_title = sanitize_filename(video_title)

    if export_mode == "safe":
        # 1. Locate raw.mp4
        raw_candidates = [
            os.path.join(temp_dir, f) for f in os.listdir(temp_dir)
            if os.path.isfile(os.path.join(temp_dir, f)) and f.startswith("raw") and f.endswith(".mp4")
        ]
        if not raw_candidates:
            raw_candidates = [
                os.path.join(temp_dir, f) for f in os.listdir(temp_dir)
                if os.path.isfile(os.path.join(temp_dir, f)) and not f.endswith(".part")
            ]
        if not raw_candidates:
            cleanup_temp_dir(temp_dir)
            raise HTTPException(status_code=500, detail="Failed to locate raw video output file.")

        raw_filepath = raw_candidates[0]
        final_safe_filepath = os.path.join(temp_dir, "final_safe.mp4")

        # 2. Run single-pass ffmpeg re-encode to strip all metadata & chapters while preserving streams
        ffmpeg_cmd = [
            "ffmpeg", "-y",
            "-i", raw_filepath,
            "-map_metadata", "-1",
            "-map_metadata:s:v", "-1",
            "-map_metadata:s:a", "-1",
            "-map_chapters", "-1",
            "-fflags", "+bitexact",
            "-c:v", "libx264",
            "-preset", "fast",
            "-crf", "18",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            final_safe_filepath
        ]
        logger.info(f"Running Safe Mode FFmpeg re-encode: {' '.join(ffmpeg_cmd)}")
        try:
            subprocess.run(ffmpeg_cmd, capture_output=True, text=True, check=True)
        except subprocess.CalledProcessError as e:
            cleanup_temp_dir(temp_dir)
            logger.error(f"FFmpeg Safe Mode re-encode failed: {e.stderr}")
            raise HTTPException(status_code=500, detail=f"Safe Mode FFmpeg re-encode failed: {e.stderr[:200]}")

        output_filepath = final_safe_filepath
        download_filename = f"{safe_title}_safe.mp4"
    else:
        # Locate generated output file in normal mode
        candidates = [
            os.path.join(temp_dir, f) for f in os.listdir(temp_dir)
            if os.path.isfile(os.path.join(temp_dir, f)) and f.endswith(".mp4")
        ]
        if not candidates:
            candidates = [
                os.path.join(temp_dir, f) for f in os.listdir(temp_dir)
                if os.path.isfile(os.path.join(temp_dir, f)) and not f.endswith(".part")
            ]

        if not candidates:
            cleanup_temp_dir(temp_dir)
            raise HTTPException(status_code=500, detail="Failed to locate the merged video output file.")

        output_filepath = candidates[0]
        download_filename = f"{safe_title}.mp4"

    logger.info(f"Serving file {output_filepath} ({os.path.getsize(output_filepath)} bytes) as '{download_filename}'")

    # 3. Stream output file to user and wipe the entire temp directory inside finally block
    def file_iterator(filepath: str, dir_to_wipe: str):
        try:
            with open(filepath, "rb") as f:
                while chunk := f.read(1024 * 1024):  # 1MB chunks
                    yield chunk
        finally:
            logger.info(f"Wiping temporary directory via finally block: {dir_to_wipe}")
            cleanup_temp_dir(dir_to_wipe)

    background_task = BackgroundTasks()
    background_task.add_task(cleanup_temp_dir, temp_dir)

    ascii_filename = re.sub(r"[^\x20-\x7E]", "_", download_filename)
    encoded_filename = urllib.parse.quote(download_filename)

    headers = {
        "Content-Disposition": f'attachment; filename="{ascii_filename}"; filename*=UTF-8\'\'{encoded_filename}',
        "Content-Length": str(os.path.getsize(output_filepath))
    }

    return StreamingResponse(
        file_iterator(output_filepath, temp_dir),
        media_type="video/mp4",
        headers=headers,
        background=background_task
    )


if __name__ == "__main__":
    import uvicorn
    uvicorn.run("app:app", host="127.0.0.1", port=8000, reload=True)
