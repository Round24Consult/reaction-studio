"""Make downloaded files readable by iOS AVFoundation (H.264/HEVC + AAC/MP3 in MP4)."""

from __future__ import annotations

import json
import logging
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

log = logging.getLogger("reaction_studio.media")

OK_VIDEO = {"h264", "hevc"}
OK_AUDIO = {"aac", "mp3"}

ProgressFn = Callable[[float], None]


@dataclass
class Probe:
    video_codec: str | None
    video_tag: str | None
    audio_codec: str | None
    duration: float | None
    width: int | None
    height: int | None


def have_ffmpeg() -> bool:
    return bool(shutil.which("ffmpeg") and shutil.which("ffprobe"))


def probe(path: Path) -> Probe:
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-print_format", "json", "-show_streams", "-show_format", str(path)],
        capture_output=True, text=True, check=True,
    ).stdout
    data = json.loads(out or "{}")
    video = next((s for s in data.get("streams", []) if s.get("codec_type") == "video"
                  and not (s.get("disposition") or {}).get("attached_pic")), None)
    audio = next((s for s in data.get("streams", []) if s.get("codec_type") == "audio"), None)
    duration = (data.get("format") or {}).get("duration")
    return Probe(
        video_codec=video.get("codec_name") if video else None,
        video_tag=video.get("codec_tag_string") if video else None,
        audio_codec=audio.get("codec_name") if audio else None,
        duration=float(duration) if duration not in (None, "N/A") else None,
        width=int(video["width"]) if video and video.get("width") else None,
        height=int(video["height"]) if video and video.get("height") else None,
    )


def moov_before_mdat(path: Path) -> bool:
    """True if the MP4 'moov' box comes before 'mdat' (fast start)."""
    try:
        with path.open("rb") as fh:
            while True:
                header = fh.read(8)
                if len(header) < 8:
                    return False
                size = int.from_bytes(header[:4], "big")
                kind = header[4:8]
                if kind == b"moov":
                    return True
                if kind == b"mdat":
                    return False
                if size == 1:
                    size = int.from_bytes(fh.read(8), "big")
                    fh.seek(size - 16, 1)
                elif size == 0:
                    return False
                else:
                    fh.seek(size - 8, 1)
    except OSError:
        return False


def _run_ffmpeg(args: list[str], duration: float | None, on_progress: ProgressFn | None) -> None:
    cmd = ["ffmpeg", "-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", *args]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert proc.stdout is not None
    for line in proc.stdout:
        key, _, value = line.strip().partition("=")
        if key == "out_time_us" and duration and on_progress and value.isdigit():
            on_progress(min(1.0, int(value) / 1_000_000 / duration))
    stderr = proc.stderr.read() if proc.stderr else ""
    if proc.wait() != 0:
        raise RuntimeError(f"ffmpeg failed: {stderr.strip()[-400:]}")


def ensure_ios_compatible(path: Path, on_progress: ProgressFn | None = None) -> tuple[Path, str]:
    """Return (final_path, action) where action is 'none', 'remux' or 'transcode'.

    H.264/HEVC + AAC/MP3 already in fast-start MP4 is left byte-for-byte alone.
    Good codecs in the wrong container (or HEVC tagged hev1, or moov at the end) are remuxed.
    Anything else is re-encoded: video to H.264 (VideoToolbox, then libx264), audio to AAC.
    """
    info = probe(path)
    if info.video_codec is None:
        raise RuntimeError("Downloaded file has no video stream")

    video_ok = info.video_codec in OK_VIDEO
    audio_ok = info.audio_codec is None or info.audio_codec in OK_AUDIO
    is_mp4 = path.suffix.lower() in (".mp4", ".m4v")
    hevc_bad_tag = info.video_codec == "hevc" and info.video_tag != "hvc1"

    if video_ok and audio_ok and is_mp4 and not hevc_bad_tag and moov_before_mdat(path):
        return path, "none"

    out = path.with_name(f"{path.stem}.ios.mp4")
    final = path.with_suffix(".mp4") if not is_mp4 else path
    maps = ["-map", "0:v:0", "-map", "0:a:0?"]
    tail = ["-movflags", "+faststart", str(out)]

    if video_ok:
        vargs = ["-c:v", "copy"] + (["-tag:v", "hvc1"] if info.video_codec == "hevc" else [])
        aargs = ["-c:a", "copy"] if audio_ok else ["-c:a", "aac", "-b:a", "192k", "-ac", "2"]
        _run_ffmpeg(["-i", str(path), *maps, *vargs, *aargs, *tail], info.duration, on_progress)
        action = "remux" if audio_ok else "transcode"
    else:
        aargs = ["-c:a", "copy"] if audio_ok else ["-c:a", "aac", "-b:a", "192k", "-ac", "2"]
        encoders = [
            ["-c:v", "h264_videotoolbox", "-b:v", "8M", "-profile:v", "high", "-pix_fmt", "yuv420p"],
            ["-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-pix_fmt", "yuv420p"],
        ]
        last_err: Exception | None = None
        for vargs in encoders:
            try:
                _run_ffmpeg(["-i", str(path), *maps, *vargs, *aargs, *tail], info.duration, on_progress)
                last_err = None
                break
            except RuntimeError as err:
                log.warning("encoder %s failed, trying next: %s", vargs[1], err)
                last_err = err
                out.unlink(missing_ok=True)
        if last_err:
            raise last_err
        action = "transcode"

    path.unlink(missing_ok=True)
    out.replace(final)
    return final, action
