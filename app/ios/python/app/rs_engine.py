"""On-device download engine for Reaction Studio (runs inside the iOS app).

yt-dlp runs in-process: iOS apps cannot start other programs, so there is no ffmpeg and no
JavaScript runtime. The engine therefore only picks formats the iPhone can use as they are
(H.264/HEVC video and AAC audio over plain HTTP(S)) and returns either one file or a video file
plus an audio file, which the app merges with AVFoundation. Anything it cannot handle raises an
error, and the app falls back to the download server.

Every public function takes a JSON string and returns a JSON string, so the native side only
has to pass strings across the C API. Errors are returned as {"error": "..."}.
"""

from __future__ import annotations

import json
import os
import re
import threading
from typing import Any, Callable
from urllib.parse import urlparse

STANDARD_HEIGHTS = (1080, 720, 480, 360)
MAX_HEIGHT = 1080
_ANSI = re.compile(r"\x1b\[[0-9;]*m")

_jobs: dict[str, dict[str, Any]] = {}
_jobs_lock = threading.Lock()


class EngineError(Exception):
    """A readable error the app can show (and fall back on)."""


class _Cancelled(Exception):
    pass


# --- helpers shared with the server's shaping (kept in sync with server/app/ytdlp_service.py) --

def validate_url(url: str) -> str:
    url = (url or "").strip()
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise EngineError("Paste a full http(s) link to a video")
    return url


def clean_error(err: BaseException) -> str:
    msg = _ANSI.sub("", str(err)).strip()
    msg = re.sub(r"^ERROR:\s*", "", msg)
    msg = re.sub(r"^\[[\w:]+\]\s*[\w-]+:\s*", "", msg)
    msg = msg.split("; please report this issue")[0]
    return (msg[:300] + "...") if len(msg) > 300 else (msg or "Could not read this link")


def platform_name(extractor_key: str | None) -> str:
    key = (extractor_key or "").lower()
    for needle, name in (("youtube", "YouTube"), ("tiktok", "TikTok"), ("instagram", "Instagram"),
                         ("facebook", "Facebook"), ("twitter", "X")):
        if needle in key:
            return name
    return extractor_key or "Unknown"


def _first_entry(info: dict[str, Any]) -> dict[str, Any]:
    while info.get("_type") in ("playlist", "multi_video") or "entries" in info:
        entries = [e for e in (info.get("entries") or []) if e]
        if not entries:
            raise EngineError("No video found at this link")
        info = entries[0]
    return info


def _res(fmt: dict[str, Any]) -> int:
    """Short side of the picture, so vertical videos are capped like horizontal ones."""
    w, h = fmt.get("width"), fmt.get("height")
    if w and h:
        return int(min(w, h))
    return int(h) if h else 0


# --- format choice without ffmpeg -----------------------------------------------------------

_VIDEO_OK = ("avc1", "avc3", "h264", "hvc1", "hev1", "h265", "hevc")
_AUDIO_OK = ("mp4a", "aac")


def _codec(fmt: dict[str, Any], key: str) -> str:
    return (fmt.get(key) or "").lower()


def _plain_http(fmt: dict[str, Any]) -> bool:
    return (fmt.get("protocol") or "https") in ("https", "http")


def _has_video(fmt: dict[str, Any]) -> bool:
    return _codec(fmt, "vcodec") not in ("none",) and (fmt.get("width") or fmt.get("height")
                                                       or _codec(fmt, "vcodec"))


def _has_audio(fmt: dict[str, Any]) -> bool:
    return _codec(fmt, "acodec") not in ("none", "")


def _video_ok(fmt: dict[str, Any]) -> bool:
    v = _codec(fmt, "vcodec")
    if v:
        return v.startswith(_VIDEO_OK)
    # Unknown codec: accept plain MP4 and let the app check that AVFoundation can read it.
    return (fmt.get("ext") or "") == "mp4"


def _audio_ok(fmt: dict[str, Any]) -> bool:
    a = _codec(fmt, "acodec")
    if a:
        return a.startswith(_AUDIO_OK)
    return (fmt.get("ext") or "") in ("mp4", "m4a")


def usable_formats(formats: list[dict[str, Any]]) -> dict[str, list[dict[str, Any]]]:
    """Splits formats into what the phone can use: combined, video-only and audio-only."""
    combined, video, audio = [], [], []
    for f in formats:
        if not _plain_http(f):
            continue
        v = _codec(f, "vcodec") != "none" and _has_video(f)
        a = _has_audio(f) or (not _codec(f, "acodec") and (f.get("ext") == "mp4"))
        if v and a and _video_ok(f) and (_audio_ok(f) or not _codec(f, "acodec")):
            combined.append(f)
        elif v and _codec(f, "acodec") == "none" and _video_ok(f):
            video.append(f)
        elif _codec(f, "vcodec") == "none" and _audio_ok(f):
            audio.append(f)
    return {"combined": combined, "video": video, "audio": audio}


def _rate(f: dict[str, Any]) -> float:
    return float(f.get("tbr") or f.get("vbr") or f.get("abr") or 0)


def pick_formats(formats: list[dict[str, Any]], cap: int) -> list[dict[str, Any]]:
    """Returns [combined] or [video, audio], best picture up to `cap` (short side).

    Raises EngineError when nothing usable exists (for example VP9/AV1 only or HLS only).
    """
    groups = usable_formats(formats)

    def best(candidates: list[dict[str, Any]]) -> dict[str, Any] | None:
        under = [f for f in candidates if _res(f) <= cap] or []
        pool = under or ([min(candidates, key=_res)] if candidates else [])
        return max(pool, key=lambda f: (_res(f), _rate(f))) if pool else None

    combined = best(groups["combined"])
    video = best(groups["video"])
    audio = max(groups["audio"], key=_rate) if groups["audio"] else None
    if video and audio and (not combined or _res(video) > _res(combined)):
        return [video, audio]
    if combined:
        return [combined]
    # A post without any sound (some Reels) only has video streams; that is fine. If it does
    # have sound in a codec the iPhone cannot use, refuse rather than return a silent video.
    if video and not any(_has_audio(f) for f in formats):
        return [video]
    raise EngineError("No format this iPhone can use directly (needs H.264 or HEVC with AAC)")


def format_spec(chosen: list[dict[str, Any]], formats: list[dict[str, Any]]) -> str:
    """yt-dlp format string for the chosen streams, each with the next best of its kind as a
    fallback in case the second lookup lists slightly different format ids."""
    groups = usable_formats(formats)
    parts = []
    for fmt in chosen:
        kind = ("combined" if fmt in groups["combined"] else
                "video" if fmt in groups["video"] else "audio")
        alternatives = sorted((f for f in groups[kind] if f is not fmt and _res(f) <= max(_res(fmt), 1)),
                              key=lambda f: (_res(f), _rate(f)), reverse=True)
        ids = [fmt["format_id"]] + [f["format_id"] for f in alternatives[:1]]
        parts.append("/".join(ids))
    return ",".join(parts)


def build_qualities(formats: list[dict[str, Any]], max_height: int = MAX_HEIGHT) -> list[dict[str, Any]]:
    groups = usable_formats(formats)
    silent = not any(_has_audio(f) for f in formats)
    pictures = groups["combined"] + (groups["video"] if (groups["audio"] or silent) else [])
    resolutions = sorted({r for f in pictures if (r := _res(f))})
    if not resolutions:
        return [{"id": "best", "label": "Best", "height": None}]
    under = [r for r in resolutions if r <= max_height]
    top = max(under) if under else min(resolutions)
    qualities = [{"id": "best", "label": f"Best ({top}p)", "height": top}]
    for std in STANDARD_HEIGHTS:
        if std > max_height or std >= top:
            continue
        if any(abs(r - std) <= std * 0.02 for r in resolutions):
            qualities.append({"id": str(std), "label": f"{std}p", "height": std})
    return qualities


def height_cap(quality: str) -> int:
    return MAX_HEIGHT if quality in ("", "best", None) else min(int(quality), MAX_HEIGHT)


def shape_resolve(url: str, info: dict[str, Any]) -> dict[str, Any]:
    info = _first_entry(info)
    formats = info.get("formats") or [info]
    pick_formats(formats, MAX_HEIGHT)  # raises if the phone cannot download it
    page = info.get("webpage_url") or url
    width, height = info.get("width"), info.get("height")
    duration = info.get("duration")
    platform = platform_name(info.get("extractor_key") or info.get("ie_key"))
    lowered = f"{url} {page}".lower()
    is_short = (
        any(part in lowered for part in ("/shorts/", "/reel/", "/reels/"))
        or platform == "TikTok"
        or bool(width and height and height > width and duration is not None and duration <= 180)
    )
    return {
        "url": page,
        "title": info.get("title") or info.get("fulltitle") or "Untitled video",
        "uploader": info.get("uploader") or info.get("channel") or info.get("uploader_id"),
        "platform": platform,
        "duration": float(duration) if duration is not None else None,
        "thumbnail": info.get("thumbnail"),
        "width": int(width) if width else None,
        "height": int(height) if height else None,
        "is_short": is_short,
        "qualities": build_qualities(formats),
    }


# --- fragmented MP4 fix ----------------------------------------------------------------------

_CONTAINERS = {b"moov", b"trak", b"mdia"}


def _walk(buf: bytearray, start: int, end: int, found: dict[bytes, list[int]]) -> None:
    import struct

    i = start
    while i + 8 <= end:
        size, kind = struct.unpack(">I4s", buf[i:i + 8])
        header = 8
        if size == 1:
            size = struct.unpack(">Q", buf[i + 8:i + 16])[0]
            header = 16
        elif size == 0:
            size = end - i
        if size < header:
            return
        found.setdefault(kind, []).append(i + header)
        if kind in _CONTAINERS:
            _walk(buf, i + header, i + size, found)
        i += size


def fix_fragmented_mp4(path: str) -> bool:
    """Zeroes the movie, track and media durations of a fragmented MP4 (DASH) file whose
    header also states the full length. AVFoundation adds the fragments to that length and
    reports twice the real duration; with zero it takes the length from the fragments, as the
    format intends. The edit is in place (same size) and nothing is re-encoded.
    Returns True when the file was changed."""
    import struct

    if not path.lower().endswith((".mp4", ".m4a", ".m4v", ".mov")):
        return False
    with open(path, "rb") as handle:
        buf = bytearray(handle.read())
    found: dict[bytes, list[int]] = {}
    _walk(buf, 0, len(buf), found)
    if b"moof" not in found or b"moov" not in found:
        return False
    changed = False
    # Full boxes: version (1 byte) + flags (3); duration offset depends on the version.
    layout = {b"mvhd": (16, 24), b"mdhd": (16, 24), b"tkhd": (20, 28)}
    for kind, (offset_v0, offset_v1) in layout.items():
        for start in found.get(kind, []):
            if buf[start] == 1:
                if struct.unpack(">Q", buf[start + offset_v1:start + offset_v1 + 8])[0]:
                    buf[start + offset_v1:start + offset_v1 + 8] = b"\0" * 8
                    changed = True
            elif struct.unpack(">I", buf[start + offset_v0:start + offset_v0 + 4])[0]:
                buf[start + offset_v0:start + offset_v0 + 4] = b"\0" * 4
                changed = True
    if changed:
        with open(path, "r+b") as handle:
            handle.write(buf)
    return changed


# --- yt-dlp plumbing --------------------------------------------------------------------------

class _QuietLogger:
    def debug(self, msg: str) -> None:
        pass

    def info(self, msg: str) -> None:
        pass

    def warning(self, msg: str) -> None:
        pass

    def error(self, msg: str) -> None:
        pass


def _params(cache_dir: str | None, extra: dict[str, Any] | None = None) -> dict[str, Any]:
    params: dict[str, Any] = {
        "quiet": True,
        "no_warnings": True,
        "noprogress": True,
        "logger": _QuietLogger(),
        "noplaylist": True,
        "playlist_items": "1",
        "socket_timeout": 60,
        "retries": 3,
        "fragment_retries": 3,
        "concurrent_fragment_downloads": 4,
        "cachedir": cache_dir or False,
        "updatetime": False,
    }
    params.update(extra or {})
    return params


def _extract(url: str, cache_dir: str | None) -> dict[str, Any]:
    import yt_dlp

    with yt_dlp.YoutubeDL(_params(cache_dir)) as ydl:
        info = ydl.extract_info(url, download=False)
    if not info:
        raise EngineError("Could not read this link")
    return info


def _json(fn: Callable[[dict[str, Any]], dict[str, Any]], arg: str) -> str:
    try:
        data = json.loads(arg) if arg else {}
        return json.dumps(fn(data))
    except EngineError as err:
        return json.dumps({"error": str(err)})
    except _Cancelled:
        return json.dumps({"error": "Cancelled", "cancelled": True})
    except Exception as err:  # yt-dlp DownloadError and anything unexpected
        return json.dumps({"error": clean_error(err)})


# --- public API (JSON in, JSON out) -----------------------------------------------------------

def version(_arg: str = "") -> str:
    def run(_: dict[str, Any]) -> dict[str, Any]:
        import platform
        import sys

        import yt_dlp

        return {"yt_dlp": yt_dlp.version.__version__, "python": platform.python_version(),
                "platform": sys.platform}

    return _json(run, "")


def resolve(arg: str) -> str:
    def run(data: dict[str, Any]) -> dict[str, Any]:
        url = validate_url(data.get("url", ""))
        return shape_resolve(url, _extract(url, data.get("cache_dir")))

    return _json(run, arg)


def download(arg: str) -> str:
    """Downloads the chosen formats into data["out_dir"].

    Returns {"files": [path] or [video_path, audio_path], "merge": bool, "title": ...}.
    """
    def run(data: dict[str, Any]) -> dict[str, Any]:
        import yt_dlp

        url = validate_url(data.get("url", ""))
        job_id = str(data.get("job_id") or "job")
        out_dir = data.get("out_dir") or os.getcwd()
        os.makedirs(out_dir, exist_ok=True)
        job = {"status": "downloading", "progress": 0.0, "stage": "Starting", "cancel": False}
        with _jobs_lock:
            _jobs[job_id] = job

        # Pick the streams from a lookup, then download them in one fresh pass, the way the yt-dlp
        # command line does: "a,b" downloads several formats as separate files (no ffmpeg needed).
        # Re-processing the lookup's result instead gets HTTP 403 from YouTube.
        info = _first_entry(_extract(url, data.get("cache_dir")))
        quality = str(data.get("quality") or "best")
        formats = info.get("formats") or [info]
        chosen = pick_formats(formats, height_cap(quality))
        spec = format_spec(chosen, formats)
        ids = [f["format_id"] for f in chosen]
        sizes = [float(f.get("filesize") or f.get("filesize_approx") or 0) for f in chosen]
        shares = [(z / sum(sizes)) for z in sizes] if all(sizes) else [1.0 / len(chosen)] * len(chosen)
        files: list[str] = []

        def hook(d: dict[str, Any]) -> None:
            if job["cancel"]:
                raise _Cancelled()
            index = min(len(files), len(chosen) - 1)
            base = sum(shares[:index])
            label = ("Downloading video" if len(chosen) > 1 and index == 0 else
                     "Downloading audio" if len(chosen) > 1 else "Downloading")
            if d.get("status") == "downloading":
                got = d.get("downloaded_bytes") or 0
                size = d.get("total_bytes") or d.get("total_bytes_estimate") or 0
                frac = (got / size) if size else 0.0
                job["progress"] = min(0.99, base + shares[index] * frac)
                job["stage"] = label
            elif d.get("status") == "finished":
                path = d.get("filename") or (d.get("info_dict") or {}).get("filepath")
                if path:
                    files.append(path)

        params = _params(data.get("cache_dir"), {
            "format": spec,
            "outtmpl": {"default": os.path.join(out_dir, "%(id)s.f%(format_id)s.%(ext)s")},
            "progress_hooks": [hook],
        })
        with yt_dlp.YoutubeDL(params) as ydl:
            ydl.extract_info(url, download=True)
        files = [f for f in files if os.path.exists(f)]
        if len(files) != len(ids):
            raise EngineError("The download finished but a file is missing")
        for path in files:
            fix_fragmented_mp4(path)

        job.update(status="done", progress=1.0, stage="Done")
        return {
            "files": files,
            "merge": len(files) == 2,
            "title": info.get("title") or "Video",
            "platform": platform_name(info.get("extractor_key")),
            "url": info.get("webpage_url") or url,
        }

    job_id = ""
    try:
        job_id = str((json.loads(arg) if arg else {}).get("job_id") or "")
    except ValueError:
        pass
    out = _json(run, arg)
    if job_id and '"error"' in out[:20]:
        with _jobs_lock:
            _jobs.setdefault(job_id, {}).update(status="error")
    return out


def progress(job_id: str) -> str:
    with _jobs_lock:
        job = dict(_jobs.get(job_id) or {"status": "unknown", "progress": 0.0, "stage": ""})
    job.pop("cancel", None)
    return json.dumps(job)


def cancel(job_id: str) -> str:
    with _jobs_lock:
        if job_id in _jobs:
            _jobs[job_id]["cancel"] = True
    return json.dumps({"ok": True})


def forget(job_id: str) -> str:
    with _jobs_lock:
        _jobs.pop(job_id, None)
    return json.dumps({"ok": True})
