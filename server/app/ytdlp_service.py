"""yt-dlp used as a library: resolve a link to metadata, download one video as MP4."""

from __future__ import annotations

import logging
import re
import shutil
import threading
import time
from pathlib import Path
from typing import Any, Callable
from urllib.parse import urlparse

import yt_dlp
from yt_dlp.utils import YoutubeDLError

from .config import Settings
from .media import ensure_ios_compatible

log = logging.getLogger("reaction_studio.ytdlp")

STANDARD_HEIGHTS = (1080, 720, 480, 360)
QUALITY_IDS = ("best", "1080", "720", "480", "360")
RESOLVE_TTL = 600.0
VIDEO_EXTS = (".mp4", ".m4v", ".mov", ".mkv", ".webm", ".flv", ".3gp", ".ts")

_ANSI = re.compile(r"\x1b\[[0-9;]*m")
_INTERMEDIATE = re.compile(r"\.f[\w-]+$|\.temp$|\.part")


class ResolveError(Exception):
    """yt-dlp could not read the link (maps to HTTP 502)."""


class BadURLError(ValueError):
    """Not an http(s) URL (maps to HTTP 400)."""


class _Logger:
    def debug(self, msg: str) -> None:
        if not msg.startswith("[download]"):
            log.debug(msg)

    def info(self, msg: str) -> None:
        log.debug(msg)

    def warning(self, msg: str) -> None:
        log.warning(_ANSI.sub("", msg))

    def error(self, msg: str) -> None:
        log.error(_ANSI.sub("", msg))


def validate_url(url: str) -> str:
    url = (url or "").strip()
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise BadURLError("Paste a full http(s) link to a video")
    return url


def clean_error(err: BaseException) -> str:
    msg = _ANSI.sub("", str(err)).strip()
    msg = re.sub(r"^ERROR:\s*", "", msg)
    msg = re.sub(r"^\[[\w:]+\]\s*[\w-]+:\s*", "", msg)  # "[youtube] abc123: "
    msg = msg.split("; please report this issue")[0]
    msg = msg.split(" Use --cookies")[0] if "--cookies" in msg and len(msg) > 200 else msg
    return (msg[:300] + "...") if len(msg) > 300 else (msg or "Could not read this link")


def platform_name(extractor_key: str | None) -> str:
    key = (extractor_key or "").lower()
    for needle, name in (("youtube", "YouTube"), ("tiktok", "TikTok"), ("instagram", "Instagram"),
                         ("facebook", "Facebook"), ("twitter", "X")):
        if needle in key:
            return name
    return extractor_key or "Unknown"


def height_cap(quality: str, max_height: int) -> int:
    if quality == "best":
        return max_height
    return min(int(quality), max_height)


def base_params(settings: Settings) -> dict[str, Any]:
    params: dict[str, Any] = {
        "quiet": True,
        "no_warnings": False,
        "noprogress": True,
        "logger": _Logger(),
        "noplaylist": True,
        "playlist_items": "1",
        "socket_timeout": 30,
        "retries": 3,
        "fragment_retries": 3,
    }
    if settings.cookies_file:
        params["cookiefile"] = str(settings.cookies_file)
    return params


def format_params(cap: int) -> dict[str, Any]:
    # Cap by the short side ("res" = min(width, height)) so vertical Shorts/Reels/TikToks keep
    # 1080x1920 instead of being filtered down to a 1080-tall stream. Prefer H.264/AAC in MP4.
    return {
        "format": "bv*+ba/b",
        "format_sort": [f"res:{cap}", "+codec:avc:m4a", "ext:mp4:m4a"],
        "merge_output_format": "mp4",
    }


def _first_entry(info: dict[str, Any]) -> dict[str, Any]:
    while info.get("_type") in ("playlist", "multi_video") or "entries" in info:
        entries = [e for e in (info.get("entries") or []) if e]
        if not entries:
            raise ResolveError("No video found at this link")
        info = entries[0]
    return info


def _res(fmt: dict[str, Any]) -> int | None:
    w, h = fmt.get("width"), fmt.get("height")
    if w and h:
        return int(min(w, h))
    return int(h) if h else None


def build_qualities(info: dict[str, Any], max_height: int) -> list[dict[str, Any]]:
    formats = info.get("formats") or [info]
    resolutions = sorted({r for f in formats if f.get("vcodec") != "none" and (r := _res(f))})
    if not resolutions:
        return [{"id": "best", "label": "Best", "height": None}]
    under = [r for r in resolutions if r <= max_height]
    best = max(under) if under else min(resolutions)
    qualities = [{"id": "best", "label": f"Best ({best}p)", "height": best}]
    for std in STANDARD_HEIGHTS:
        if std > max_height or std >= best:
            continue
        if any(abs(r - std) <= std * 0.02 for r in resolutions):
            qualities.append({"id": str(std), "label": f"{std}p", "height": std})
    return qualities


def shape_resolve(url: str, info: dict[str, Any], max_height: int) -> dict[str, Any]:
    info = _first_entry(info)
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
        "qualities": build_qualities(info, max_height),
    }


_TRANSIENT = re.compile(r"timed out|Connection (reset|refused|aborted)|TransportError|"
                        r"Temporary failure|Remote end closed|HTTP Error 5\d\d", re.I)
NETWORK_ATTEMPTS = 3


def _extract(params: dict[str, Any], url: str, download: bool) -> dict[str, Any] | None:
    """Run extract_info, retrying the whole extraction on transient network errors."""
    for attempt in range(1, NETWORK_ATTEMPTS + 1):
        try:
            with yt_dlp.YoutubeDL(params) as ydl:
                return ydl.extract_info(url, download=download)
        except YoutubeDLError as err:
            if attempt == NETWORK_ATTEMPTS or not _TRANSIENT.search(str(err)):
                raise
            log.warning("network error (attempt %d/%d), retrying: %s", attempt, NETWORK_ATTEMPTS,
                        clean_error(err))
            time.sleep(1.5 * attempt)
    return None


class Resolver:
    """Resolve links with a 10-minute in-memory cache."""

    def __init__(self, settings: Settings):
        self.settings = settings
        self._cache: dict[str, tuple[float, dict[str, Any]]] = {}
        self._lock = threading.Lock()

    def resolve(self, url: str) -> dict[str, Any]:
        url = validate_url(url)
        now = time.monotonic()
        with self._lock:
            hit = self._cache.get(url)
            if hit and now - hit[0] < RESOLVE_TTL:
                return hit[1]
        params = {**base_params(self.settings), **format_params(self.settings.max_height),
                  "skip_download": True}
        try:
            info = _extract(params, url, download=False)
        except YoutubeDLError as err:
            raise ResolveError(clean_error(err)) from err
        if not info:
            raise ResolveError("No video found at this link")
        result = shape_resolve(url, info, self.settings.max_height)
        with self._lock:
            self._cache = {k: v for k, v in self._cache.items() if now - v[0] < RESOLVE_TTL}
            self._cache[url] = (now, result)
        return result


# --- downloading -------------------------------------------------------------------------

ProgressCallback = Callable[..., None]  # (progress=None, status=None, stage=None, title=None)


class _ProgressTracker:
    """Map yt-dlp per-format byte progress onto 0..0.9, weighted by format size."""

    def __init__(self, report: ProgressCallback):
        self.report = report
        self.last = 0.0

    def _emit(self, value: float, **kw: Any) -> None:
        self.last = max(self.last, min(value, 0.9))
        self.report(progress=self.last, **kw)

    def hook(self, d: dict[str, Any]) -> None:
        status = d.get("status")
        info = d.get("info_dict") or {}
        requested = info.get("requested_formats") or []
        fmt_id = info.get("format_id")
        ids = [f.get("format_id") for f in requested]
        idx = ids.index(fmt_id) if fmt_id in ids else 0
        n = max(len(requested), 1)
        sizes = [f.get("filesize") or f.get("filesize_approx") or 0 for f in requested]
        if requested and all(sizes):
            total = float(sum(sizes))
            base, span = sum(sizes[:idx]) / total, sizes[idx] / total
        else:
            base, span = idx / n, 1 / n
        if n > 1:
            is_audio = info.get("vcodec") == "none"
            stage = "Downloading audio" if is_audio else "Downloading video"
        else:
            stage = "Downloading"
        if status == "downloading":
            done = d.get("downloaded_bytes") or 0
            total_bytes = d.get("total_bytes") or d.get("total_bytes_estimate")
            frac = (done / total_bytes) if total_bytes else 0.0
            if not total_bytes and d.get("fragment_count"):
                frac = (d.get("fragment_index") or 0) / d["fragment_count"]
            self._emit(0.9 * (base + span * min(frac, 1.0)), status="downloading", stage=stage,
                       title=info.get("title"))
        elif status == "finished":
            self._emit(0.9 * (base + span), status="downloading", stage=stage, title=info.get("title"))

    def pp_hook(self, d: dict[str, Any]) -> None:
        if d.get("status") not in ("started", "processing"):
            return
        name = d.get("postprocessor") or ""
        stage = "Merging video and audio" if "Merger" in name else "Processing"
        self.report(progress=max(self.last, 0.9), status="processing", stage=stage)


def _find_output(info: dict[str, Any], job_dir: Path) -> Path:
    for item in info.get("requested_downloads") or []:
        fp = item.get("filepath") or item.get("_filename")
        if fp and Path(fp).is_file():
            return Path(fp)
    candidates = [p for p in job_dir.iterdir()
                  if p.suffix.lower() in VIDEO_EXTS and not _INTERMEDIATE.search(p.stem)]
    if not candidates:
        candidates = [p for p in job_dir.iterdir() if p.suffix.lower() in VIDEO_EXTS]
    if not candidates:
        raise ResolveError("Download finished but no video file was written")
    return max(candidates, key=lambda p: p.stat().st_size)


def download_video(url: str, quality: str, job_dir: Path, settings: Settings,
                   report: ProgressCallback) -> Path:
    """Download one video into job_dir and return an AVFoundation-friendly MP4 path."""
    url = validate_url(url)
    if not shutil.which("ffmpeg"):
        log.warning("ffmpeg not found: downloads limited to single-file formats")
    job_dir.mkdir(parents=True, exist_ok=True)
    tracker = _ProgressTracker(report)
    params = {
        **base_params(settings),
        **format_params(height_cap(quality, settings.max_height)),
        "outtmpl": {"default": str(job_dir / "%(title).80B-%(id)s.%(ext)s")},
        "restrictfilenames": True,
        "progress_hooks": [tracker.hook],
        "postprocessor_hooks": [tracker.pp_hook],
        "overwrites": True,
    }
    try:
        info = _extract(params, url, download=True)
    except YoutubeDLError as err:
        raise ResolveError(clean_error(err)) from err
    if not info:
        raise ResolveError("No video found at this link")
    info = _first_entry(info)
    report(title=info.get("title"))
    path = _find_output(info, job_dir)

    report(progress=0.92, status="processing", stage="Checking format")

    def conv_progress(frac: float) -> None:
        report(progress=0.92 + 0.07 * frac, status="processing", stage="Converting to H.264")

    final, action = ensure_ios_compatible(path, conv_progress)
    log.info("job file %s ready (%s)", final.name, action)
    return final
