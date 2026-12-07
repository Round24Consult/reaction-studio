"""End-to-end test of screen mirroring on macOS.

Builds one binary from the Mac helper's encoder, the shared wire format and the iPhone receiver's
code, streams a test pattern over a loopback connection (main.swift checks the live view, the
connection rules and the recording), then checks the recorded MP4 with ffprobe and ffmpeg.

Run: python3 -I mirror/test_harness/run_tests.py   (needs Xcode and ffmpeg)
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
RECEIVER = os.path.join(ROOT, "packages/screen_mirror/ios/screen_mirror/Sources/screen_mirror")
SOURCES = [
    os.path.join(RECEIVER, "MirrorWire.swift"),
    os.path.join(RECEIVER, "MirrorMedia.swift"),
    os.path.join(RECEIVER, "MirrorReceiver.swift"),
    os.path.join(ROOT, "mirror/Sources/rv24-mirror/H264Encoder.swift"),
    os.path.join(HERE, "main.swift"),
]
PALETTE = [(220, 40, 40), (40, 180, 60), (40, 80, 220), (230, 200, 40), (160, 60, 200), (40, 200, 200)]


def fail(message: str) -> None:
    print(f"FAIL {message}")
    sys.exit(1)


def frame_rgb(path: str, t: float, x: int, y: int) -> tuple[int, int, int]:
    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-ss", f"{t}", "-i", path, "-frames:v", "1",
         "-vf", f"crop=2:2:{x}:{y}", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        capture_output=True, check=True).stdout
    if len(raw) < 3:
        fail(f"no frame at {t} s")
    return raw[0], raw[1], raw[2]


def nearest(color: tuple[int, int, int]) -> int:
    return min(range(len(PALETTE)), key=lambda i: sum((a - b) ** 2 for a, b in zip(color, PALETTE[i])))


def main() -> None:
    work = tempfile.mkdtemp(prefix="mirror-harness-")
    binary = os.path.join(work, "mirror-harness")
    build = subprocess.run(["xcrun", "swiftc", "-O", *SOURCES, "-o", binary], capture_output=True, text=True)
    if build.returncode != 0:
        fail(f"swiftc failed:\n{build.stderr}")
    output = os.path.join(work, "screen.mp4")
    run = subprocess.run([binary, output], text=True)
    if run.returncode != 0:
        sys.exit(run.returncode)

    probe = json.loads(subprocess.run(
        ["ffprobe", "-v", "error", "-print_format", "json", "-show_streams", "-show_format", output],
        capture_output=True, text=True, check=True).stdout)
    video = [s for s in probe["streams"] if s["codec_type"] == "video"]
    if len(video) != 1 or video[0]["codec_name"] != "h264":
        fail(f"expected one H.264 track, got {[s['codec_name'] for s in video]}")
    print("ok   the recording is one H.264 track")
    size = (video[0]["width"], video[0]["height"])
    if size != (1280, 800):
        fail(f"expected 1280x800, got {size}")
    print("ok   at the Mac's size, 1280x800")
    duration = float(probe["format"]["duration"])
    if abs(duration - 4.0) > 0.4:
        fail(f"expected about 4 s, got {duration:.2f} s")
    print(f"ok   {duration:.2f} s long")

    # The pattern changes colour every second; the file covers seconds 1-5 of the stream, so
    # early and late frames must show different colours from the palette.
    early = frame_rgb(output, 0.4, 640, 600)
    late = frame_rgb(output, 3.6, 640, 600)
    for name, color in (("early", early), ("late", late)):
        i = nearest(color)
        if sum((a - b) ** 2 for a, b in zip(color, PALETTE[i])) > 3 * 30 ** 2:
            fail(f"{name} frame colour {color} is not from the test pattern")
    if nearest(early) == nearest(late):
        fail(f"early and late frames show the same colour {early} / {late}")
    print(f"ok   frames show the pattern: {early} early, {late} late")
    print("mirror harness passed")


if __name__ == "__main__":
    main()
