#!/usr/bin/env python3
"""End-to-end tests for ComposerCore on macOS.

Builds fixture clips with ffmpeg, runs exports through the Swift harness and checks the
output's pixels (pane placement, orientation, mirroring, freeze frames, held last frame)
and audio (silent source during a freeze). Run: python3 -I test_harness/run_tests.py
"""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
CORE = os.path.join(ROOT, "ios/reaction_composer/Sources/reaction_composer/ComposerCore.swift")
TRANSCRIBER = os.path.join(ROOT, "ios/reaction_composer/Sources/reaction_composer/Transcriber.swift")
TEXT = os.path.join(ROOT, "ios/reaction_composer/Sources/reaction_composer/TextRenderer.swift")
AUDIO = os.path.join(ROOT, "ios/reaction_composer/Sources/reaction_composer/AudioTools.swift")
EFFECTS = os.path.join(ROOT, "ios/reaction_composer/Sources/reaction_composer/FrameEffects.swift")
RETOUCH = os.path.join(ROOT, "ios/reaction_composer/Sources/reaction_composer/Retouch.swift")
ANALYSIS = os.path.join(ROOT, "ios/reaction_composer/Sources/reaction_composer/TakeAnalysis.swift")
BIN = os.path.join(ROOT, "build/composer-harness")

COLORS = {
    "red": (255, 0, 0), "blue": (0, 0, 255), "green": (0, 128, 0),  # ffmpeg "green" is #008000
    "magenta": (255, 0, 255), "cyan": (0, 255, 255), "yellow": (255, 255, 0),
    "black": (0, 0, 0),
}


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw)


def ffmpeg(*args):
    run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *args])


def make_fixtures(d):
    """source.mp4: 640x360, 6s. 0-2s red|blue, 2-4s green|magenta, 4-6s cyan|yellow, 440 Hz.
    source_short.mp4: first 3s of source.
    cam_portrait.mp4: 360x640, 6s, top-left green, top-right cyan, bottom yellow, 880 Hz.
    cam_rotated.mp4: the same picture stored as 640x360 with a 90-degree display rotation,
    the way an iPhone stores portrait video."""
    def halves(left, right, path, dur=2):
        ffmpeg("-f", "lavfi", "-i", f"color=c={left}:s=320x360:d={dur}:r=30",
               "-f", "lavfi", "-i", f"color=c={right}:s=320x360:d={dur}:r=30",
               "-filter_complex", "[0][1]hstack", "-c:v", "libx264", "-pix_fmt", "yuv420p", path)
    parts = []
    for i, (l, r) in enumerate([("red", "blue"), ("green", "magenta"), ("cyan", "yellow")]):
        p = os.path.join(d, f"part{i}.mp4")
        halves(l, r, p)
        parts.append(p)
    lst = os.path.join(d, "parts.txt")
    with open(lst, "w") as f:
        f.writelines(f"file '{p}'\n" for p in parts)
    silent = os.path.join(d, "source_silent.mp4")
    ffmpeg("-f", "concat", "-safe", "0", "-i", lst, "-c", "copy", silent)
    src = os.path.join(d, "source.mp4")
    ffmpeg("-i", silent, "-f", "lavfi", "-i", "sine=frequency=440:duration=6",
           "-c:v", "copy", "-c:a", "aac", "-shortest", src)
    short = os.path.join(d, "source_short.mp4")
    ffmpeg("-i", src, "-t", "3", "-c:v", "libx264", "-c:a", "aac", short)

    cam = os.path.join(d, "cam_portrait.mp4")
    ffmpeg("-f", "lavfi", "-i", "color=c=green:s=180x320:d=6:r=30",
           "-f", "lavfi", "-i", "color=c=cyan:s=180x320:d=6:r=30",
           "-f", "lavfi", "-i", "color=c=yellow:s=360x320:d=6:r=30",
           "-f", "lavfi", "-i", "sine=frequency=880:duration=6",
           "-filter_complex", "[0][1]hstack[top];[top][2]vstack[v]",
           "-map", "[v]", "-map", "3:a", "-c:v", "libx264", "-pix_fmt", "yuv420p",
           "-c:a", "aac", cam)
    raw = os.path.join(d, "cam_landscape_raw.mp4")
    ffmpeg("-noautorotate", "-i", cam, "-vf", "transpose=2", "-c:v", "libx264",
           "-pix_fmt", "yuv420p", "-c:a", "copy", raw)
    rot = os.path.join(d, "cam_rotated.mp4")
    ffmpeg("-display_rotation:v:0", "-90", "-i", raw, "-c", "copy", rot)
    return src, short, cam, rot


def probe(path):
    out = run(["ffprobe", "-v", "error", "-show_entries",
               "stream=codec_type,codec_name,width,height:format=duration",
               "-of", "json", path]).stdout
    return json.loads(out)


def frame_rgb(path, t, w, h):
    """Displayed frame at time t (ffmpeg applies rotation metadata) as rgb24 bytes."""
    seek = [] if t is None else ["-ss", str(t)]  # ffmpeg returns nothing when seeking a still image
    data = subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", *seek, "-i", path,
         "-frames:v", "1", "-vf", f"scale={w}:{h}", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        check=True, capture_output=True).stdout
    assert len(data) == w * h * 3, f"short frame read: {len(data)}"
    return data


def pixel(data, w, h, nx, ny):
    x = min(w - 1, int(nx * w))
    y = min(h - 1, int(ny * h))
    i = (y * w + x) * 3
    return tuple(data[i:i + 3])


def nearest(rgb):
    return min(COLORS, key=lambda c: sum((a - b) ** 2 for a, b in zip(COLORS[c], rgb)))


def mean_volume(path, start, end):
    res = subprocess.run(
        ["ffmpeg", "-hide_banner", "-ss", str(start), "-t", str(end - start), "-i", path,
         "-af", "volumedetect", "-vn", "-f", "null", "-"],
        capture_output=True, text=True)
    for line in res.stderr.splitlines():
        if "mean_volume" in line:
            return float(line.split("mean_volume:")[1].split("dB")[0])
    return -200.0


def region(data, w, h, x0, x1, y0, y1):
    """Pixels in a normalized box, as (r, g, b) tuples."""
    out = []
    for y in range(int(y0 * h), int(y1 * h)):
        for x in range(int(x0 * w), int(x1 * w)):
            i = (y * w + x) * 3
            out.append(tuple(data[i:i + 3]))
    return out


def count(pixels, test):
    return sum(1 for p in pixels if test(*p))


FAILS = []


def check(name, cond, detail=""):
    print(f"  {'PASS' if cond else 'FAIL'} {name}{(' - ' + detail) if detail and not cond else ''}")
    if not cond:
        FAILS.append(name)


def expect_colors(name, path, t, w, h, points):
    data = frame_rgb(path, t, w, h)
    for (nx, ny), want in points:
        got = nearest(pixel(data, w, h, nx, ny))
        check(f"{name} t={t} ({nx},{ny}) is {want}", got == want, f"got {got} {pixel(data, w, h, nx, ny)}")


def export(d, name, **job):
    out = os.path.join(d, f"{name}.mp4")
    job.setdefault("fps", 30)
    job.setdefault("sourceVolume", 1.0)
    job.setdefault("micVolume", 1.0)
    job["outputPath"] = out
    jp = os.path.join(d, f"{name}.json")
    with open(jp, "w") as f:
        json.dump(job, f)
    res = subprocess.run([BIN, jp], capture_output=True, text=True)
    print(f"[{name}] {res.stdout.strip().splitlines()[-1] if res.stdout.strip() else res.stderr.strip()}")
    check(f"{name} export succeeded", res.returncode == 0, res.stdout + res.stderr)
    return out


def pane(content, x, y, w, h, fill=True, radius=0.0, mirror=False):
    return {"content": content, "x": x, "y": y, "width": w, "height": h,
            "fill": fill, "cornerRadius": radius, "mirror": mirror}


def main():
    os.makedirs(os.path.dirname(BIN), exist_ok=True)  # build/ is git-ignored, so absent in CI
    build = subprocess.run(["swiftc", "-O", CORE, TRANSCRIBER, TEXT, AUDIO, EFFECTS, RETOUCH, ANALYSIS, os.path.join(os.path.dirname(ANALYSIS), "WhistleStudio.swift"), os.path.join(HERE, "main.swift"), "-o", BIN],
                           capture_output=True, text=True)
    if build.returncode != 0:
        sys.exit(f"swiftc failed:\n{build.stderr}")
    with tempfile.TemporaryDirectory() as d:
        src, short, cam, rot = make_fixtures(d)

        print("fixture sanity")
        expect_colors("cam_rotated displays upright", rot, 1.0, 360, 640,
                      [((0.25, 0.25), "green"), ((0.75, 0.25), "cyan"), ((0.5, 0.75), "yellow")])

        print("split 9:16, rotated camera, straight playback")
        out = export(d, "split", sourcePath=src, cameraPath=rot, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 0.5), pane("camera", 0, 0.5, 1, 0.5)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}])
        info = probe(out)
        streams = {s["codec_type"]: s for s in info["streams"]}
        check("video is h264", streams.get("video", {}).get("codec_name") == "h264")
        check("audio is aac", streams.get("audio", {}).get("codec_name") == "aac")
        check("render size 360x640", (streams["video"]["width"], streams["video"]["height"]) == (360, 640))
        dur = float(info["format"]["duration"])
        check("duration = camera duration", abs(dur - 6.0) < 0.15, f"{dur}")
        expect_colors("split", out, 0.5, 360, 640, [
            ((0.2, 0.25), "red"), ((0.8, 0.25), "blue"),
            ((0.25, 0.6), "green"), ((0.75, 0.6), "cyan"), ((0.5, 0.9), "yellow")])
        expect_colors("split", out, 3.0, 360, 640, [((0.2, 0.25), "green"), ((0.8, 0.25), "magenta")])

        print("freeze: play 0-1, freeze 1-3 at 1.0, play 3-6 from 1.0")
        out = export(d, "freeze", sourcePath=src, cameraPath=cam, width=360, height=640, micVolume=0.0,
                     panes=[pane("source", 0, 0, 1, 0.5), pane("camera", 0, 0.5, 1, 0.5)],
                     segments=[{"camStart": 0, "camEnd": 1, "sourceStart": 0, "freeze": False},
                               {"camStart": 1, "camEnd": 3, "sourceStart": 1.0, "freeze": True},
                               {"camStart": 3, "camEnd": 6, "sourceStart": 1.0, "freeze": False}])
        expect_colors("freeze holds frame", out, 2.5, 360, 640, [((0.2, 0.25), "red"), ((0.8, 0.25), "blue")])
        expect_colors("after freeze resumes", out, 4.5, 360, 640, [((0.2, 0.25), "green")])
        quiet = mean_volume(out, 1.3, 2.7)
        loud = mean_volume(out, 3.5, 5.5)
        check("source audio silent during freeze", quiet < -50, f"{quiet} dB")
        check("source audio present after freeze", loud > -30, f"{loud} dB")
        dur = float(probe(out)["format"]["duration"])
        check("freeze export duration = camera", abs(dur - 6.0) < 0.15, f"{dur}")

        print("source shorter than take: hold last frame")
        out = export(d, "hold", sourcePath=short, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 0.5), pane("camera", 0, 0.5, 1, 0.5)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}])
        expect_colors("held last frame", out, 5.0, 360, 640, [((0.2, 0.25), "green"), ((0.8, 0.25), "magenta")])

        print("16:9 picture-in-picture, rounded mirrored bubble")
        bx, by, bw, bh = 0.68, 0.45, 0.28, 0.5
        out = export(d, "pip", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1),
                            pane("camera", bx, by, bw, bh, radius=0.08, mirror=True)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}])
        expect_colors("pip", out, 0.5, 640, 360, [
            ((0.2, 0.5), "red"),
            ((bx + bw * 0.3, by + bh * 0.2), "cyan"),     # mirrored: cyan now on the left
            ((bx + bw * 0.7, by + bh * 0.2), "green"),
            ((bx + bw * 0.5, by + bh * 0.85), "yellow"),
            ((bx + 0.004, by + 0.008), "blue"),           # rounded corner shows source behind
        ])

        print("fit mode letterboxes over a blurred copy")
        out = export(d, "fit", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 1, fill=False)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}])
        data = frame_rgb(out, 0.5, 360, 640)
        check("fit centre-left red", nearest(pixel(data, 360, 640, 0.2, 0.5)) == "red")
        check("fit centre-right blue", nearest(pixel(data, 360, 640, 0.8, 0.5)) == "blue")
        top = pixel(data, 360, 640, 0.5, 0.1)
        check("fit band is blurred fill, not black", sum(top) > 60, f"{top}")

        print("cameraOnly layout and fps 60")
        out = export(d, "camonly", sourcePath=src, cameraPath=rot, width=1080, height=1920, fps=60,
                     panes=[pane("camera", 0, 0, 1, 1)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}])
        expect_colors("camonly", out, 1.0, 270, 480, [((0.25, 0.2), "green"), ((0.5, 0.8), "yellow")])
        rate = run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                    "stream=avg_frame_rate", "-of", "csv=p=0", out]).stdout.strip()
        num, den = (int(x) for x in rate.split("/"))
        check("60 fps output", abs(num / den - 60) < 1, rate)

        print("photo as the source (split 9:16 and pip 16:9)")
        png = os.path.join(d, "photo.png")
        ffmpeg("-f", "lavfi", "-i", "color=c=red:s=320x360:d=1", "-f", "lavfi", "-i",
               "color=c=blue:s=320x360:d=1", "-filter_complex", "[0][1]hstack", "-frames:v", "1", png)
        out = export(d, "photo_split", sourcePath=png, cameraPath=cam, width=360, height=640, sourceIsImage=True,
                     panes=[pane("source", 0, 0, 1, 0.5), pane("camera", 0, 0.5, 1, 0.5)], segments=[])
        expect_colors("photo split", out, 3.0, 360, 640, [
            ((0.2, 0.25), "red"), ((0.8, 0.25), "blue"), ((0.25, 0.6), "green"), ((0.5, 0.9), "yellow")])
        info = probe(out)
        dur = float(info["format"]["duration"])
        check("photo export lasts as long as the camera take", abs(dur - 6.0) < 0.15, f"{dur}")
        audio = [s for s in info["streams"] if s["codec_type"] == "audio"]
        check("photo export has one audio track (the mic)", len(audio) == 1, f"{audio}")
        out = export(d, "photo_pip", sourcePath=png, cameraPath=cam, width=640, height=360, sourceIsImage=True,
                     panes=[pane("camera", 0, 0, 1, 1), pane("source", 0.05, 0.05, 0.3, 0.3)], segments=[])
        expect_colors("photo bubble", out, 2.0, 640, 360, [((0.10, 0.20), "red"), ((0.30, 0.20), "blue")])

        print("cuts: keep 0-2 and 4-6 of the take (camera clock), source plays throughout")
        out = export(d, "cuts", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 0.5), pane("camera", 0, 0.5, 1, 0.5)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     clips=[{"camStart": 0, "camEnd": 2}, {"camStart": 4, "camEnd": 6}])
        dur = float(probe(out)["format"]["duration"])
        check("cut export lasts the kept 4 s", abs(dur - 4.0) < 0.15, f"{dur}")
        expect_colors("before the cut", out, 1.0, 360, 640, [((0.2, 0.25), "red"), ((0.8, 0.25), "blue")])
        expect_colors("after the cut jumps to take 4-6", out, 3.0, 360, 640,
                      [((0.2, 0.25), "cyan"), ((0.8, 0.25), "yellow")])
        loud = mean_volume(out, 2.3, 3.7)
        check("audio continues after the cut", loud > -30, f"{loud} dB")

        print("cuts with a freeze: the frozen frame survives the cut")
        out = export(d, "cut_freeze", sourcePath=src, cameraPath=cam, width=360, height=640, micVolume=0.0,
                     panes=[pane("source", 0, 0, 1, 0.5), pane("camera", 0, 0.5, 1, 0.5)],
                     segments=[{"camStart": 0, "camEnd": 1, "sourceStart": 0, "freeze": False},
                               {"camStart": 1, "camEnd": 5, "sourceStart": 1.0, "freeze": True},
                               {"camStart": 5, "camEnd": 6, "sourceStart": 1.0, "freeze": False}],
                     clips=[{"camStart": 0.5, "camEnd": 1.5}, {"camStart": 4.5, "camEnd": 6}])
        dur = float(probe(out)["format"]["duration"])
        check("cut+freeze export lasts 2.5 s", abs(dur - 2.5) < 0.15, f"{dur}")
        expect_colors("frozen frame after the cut", out, 1.2, 360, 640, [((0.2, 0.25), "red")])
        expect_colors("play resumes from 1.0 after the freeze", out, 2.3, 360, 640, [((0.2, 0.25), "red")])
        quiet = mean_volume(out, 1.05, 1.45)
        check("source stays silent in the frozen part", quiet < -50, f"{quiet} dB")

        print("zoom: 2x on the source's left half")
        out = export(d, "zoom", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     sourceZoom=[{"t": 0, "scale": 2, "cx": 0.25, "cy": 0.5}])
        expect_colors("zoomed into the red half", out, 0.5, 640, 360,
                      [((0.1, 0.5), "red"), ((0.9, 0.5), "red"), ((0.5, 0.1), "red")])

        print("zoom keyframes: whole picture at 0 s, 2x on the right half from 4 s")
        out = export(d, "zoomkeys", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     sourceZoom=[{"t": 0, "scale": 1, "cx": 0.5, "cy": 0.5},
                                 {"t": 4, "scale": 2, "cx": 0.75, "cy": 0.5}])
        expect_colors("start shows both halves", out, 0.05, 640, 360, [((0.2, 0.5), "red"), ((0.8, 0.5), "blue")])
        expect_colors("after the last key it holds on the right half", out, 5.0, 640, 360,
                      [((0.1, 0.5), "yellow"), ((0.9, 0.5), "yellow")])

        print("zoom keys follow the take clock across a cut")
        out = export(d, "zoomcut", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     clips=[{"camStart": 0, "camEnd": 1}, {"camStart": 5, "camEnd": 6}],
                     sourceZoom=[{"t": 4.9, "scale": 1, "cx": 0.5, "cy": 0.5},
                                 {"t": 5.0, "scale": 2, "cx": 0.25, "cy": 0.5}])
        expect_colors("before the cut: no zoom yet", out, 0.5, 640, 360, [((0.2, 0.5), "red"), ((0.8, 0.5), "blue")])
        expect_colors("after the cut: take 5+ is zoomed on the left (cyan)", out, 1.5, 640, 360,
                      [((0.1, 0.5), "cyan"), ((0.9, 0.5), "cyan")])

        print("zoom in a fitted window grows the picture into the bands")
        # 16:9 source in a 9:16 window over cyan: fitted it is a 0.32-high band in the middle.
        out = export(d, "fitzoom", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 1, fill=False)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     background={"red": 0, "green": 1, "blue": 1, "blur": False},
                     sourceZoom=[{"t": 0, "scale": 2, "cx": 0.25, "cy": 0.5}])
        expect_colors("2x on the red half, twice as tall, bands still above and below", out, 0.5, 360, 640,
                      [((0.1, 0.5), "red"), ((0.9, 0.5), "red"), ((0.5, 0.25), "red"), ((0.5, 0.05), "cyan")])
        out = export(d, "fitzoomcover", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 1, fill=False)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     background={"red": 0, "green": 1, "blue": 1, "blur": False},
                     sourceZoom=[{"t": 0, "scale": 4, "cx": 0.25, "cy": 0.5}])
        expect_colors("4x covers the whole window", out, 0.5, 360, 640,
                      [((0.5, 0.02), "red"), ((0.5, 0.98), "red"), ((0.02, 0.5), "red")])

        print("a filled window can be moved along the cropped side without zooming")
        out = export(d, "fillpan", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 1)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     sourceZoom=[{"t": 0, "scale": 1, "cx": 0.1, "cy": 0.5}])
        expect_colors("moved to the left edge: only red", out, 0.5, 360, 640, [((0.1, 0.5), "red"), ((0.9, 0.5), "red")])
        out = export(d, "fillcentre", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 1)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}])
        expect_colors("not moved: the middle, red then blue", out, 0.5, 360, 640, [((0.1, 0.5), "red"), ((0.9, 0.5), "blue")])

        print("background colour with inset windows, and fit over the colour")
        out = export(d, "bgcolor", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0.05, 0.05, 0.9, 0.4, radius=0.03),
                            pane("camera", 0.05, 0.5, 0.9, 0.45, radius=0.03)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     background={"red": 1, "green": 0, "blue": 1, "blur": False})
        expect_colors("inset windows over magenta", out, 0.5, 360, 640, [
            ((0.01, 0.01), "magenta"), ((0.5, 0.475), "magenta"), ((0.99, 0.99), "magenta"),
            ((0.2, 0.25), "red"), ((0.5, 0.9), "yellow")])
        out = export(d, "fitcolor", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 1, fill=False)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     background={"red": 0, "green": 1, "blue": 1, "blur": False})
        expect_colors("fit band shows the colour, not a blur", out, 0.5, 360, 640,
                      [((0.5, 0.1), "cyan"), ((0.2, 0.5), "red"), ((0.5, 0.9), "cyan")])

        print("blurred background behind inset windows")
        out = export(d, "bgblur", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0.1, 0.1, 0.8, 0.35, radius=0.03),
                            pane("camera", 0.1, 0.55, 0.8, 0.35, radius=0.03)],
                     segments=[{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}],
                     background={"red": 0, "green": 0, "blue": 0, "blur": True})
        corner = pixel(frame_rgb(out, 0.5, 360, 640), 360, 640, 0.03, 0.5)
        check("blurred background is not black", sum(corner) > 60, f"{corner}")

        print("speed: 2x for the first 2 s of camera, then normal; a skip; a held frame")
        # Camera 0-2: source 0-4 at 2x. Camera 2-3: hold the frame at 4.5. Camera 3-6: source 1-4.
        out = export(d, "speed", sourcePath=src, cameraPath=cam, width=360, height=640, micVolume=0.0,
                     panes=[pane("source", 0, 0, 1, 0.5), pane("camera", 0, 0.5, 1, 0.5)],
                     segments=[{"camStart": 0, "camEnd": 2, "sourceStart": 0, "freeze": False, "speed": 2},
                               {"camStart": 2, "camEnd": 3, "sourceStart": 4.5, "freeze": True},
                               {"camStart": 3, "camEnd": 6, "sourceStart": 1, "freeze": False}])
        dur = float(probe(out)["format"]["duration"])
        check("speed export keeps the camera's length", abs(dur - 6.0) < 0.15, f"{dur}")
        expect_colors("2x: camera 0.5 s shows source 1 s", out, 0.5, 360, 640, [((0.2, 0.25), "red")])
        expect_colors("2x: camera 1.5 s shows source 3 s", out, 1.5, 360, 640, [((0.2, 0.25), "green")])
        expect_colors("held frame from source 4.5 s", out, 2.5, 360, 640, [((0.2, 0.25), "cyan")])
        expect_colors("then normal speed from source 1 s", out, 4.5, 360, 640, [((0.2, 0.25), "green")])
        loud = mean_volume(out, 0.3, 1.7)
        quiet = mean_volume(out, 2.2, 2.8)
        check("sped-up part has sound", loud > -30, f"{loud} dB")
        check("held frame is silent", quiet < -50, f"{quiet} dB")

        print("text overlay: a red box with text from 1 s to 3 s")
        whole = [{"camStart": 0, "camEnd": 6, "sourceStart": 0, "freeze": False}]
        out = export(d, "text", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                     overlays=[{"id": "t1", "kind": "text", "start": 1, "end": 3, "cx": 0.5, "cy": 0.5,
                                "size": 0.12, "text": "Hi", "textStyle": "box", "color": 0x00C800}])
        on = region(frame_rgb(out, 2.0, 640, 360), 640, 360, 0.4, 0.6, 0.4, 0.6)
        off = region(frame_rgb(out, 4.0, 640, 360), 640, 360, 0.4, 0.6, 0.4, 0.6)
        greenish = lambda r, g, b: g > 150 and r < 80 and b < 80
        check("the text box shows while it's on", count(on, greenish) > len(on) * 0.3, f"{count(on, greenish)}/{len(on)}")
        check("and is gone after its end", count(off, greenish) < len(off) * 0.05, f"{count(off, greenish)}")

        print("picture and video overlays")
        sticker = os.path.join(d, "sticker.png")
        ffmpeg("-f", "lavfi", "-i", "color=c=magenta:s=200x100:d=1", "-frames:v", "1", sticker)
        out = export(d, "media", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                     overlays=[{"id": "p1", "kind": "image", "start": 0, "end": 6, "cx": 0.25, "cy": 0.3,
                                "size": 0.3, "path": sticker},
                               {"id": "v1", "kind": "video", "start": 1, "end": 5, "cx": 0.75, "cy": 0.5,
                                "size": 0.2, "path": cam}])
        expect_colors("picture overlay", out, 0.5, 640, 360, [((0.25, 0.3), "magenta"), ((0.75, 0.5), "blue")])
        # The camera clip is portrait: green|cyan on top, yellow at the bottom. Width 0.2 of 640 = 128 px,
        # so it is 227 px tall, centred.
        expect_colors("video overlay plays its own frames", out, 2.0, 640, 360,
                      [((0.75 - 0.05, 0.5 - 0.15), "green"), ((0.75 + 0.05, 0.5 - 0.15), "cyan"), ((0.75, 0.5 + 0.2), "yellow")])
        expect_colors("video overlay gone after its end", out, 5.5, 640, 360, [((0.75, 0.5 + 0.2), "yellow")])

        print("captions: classic box, and the highlight moving word to word")
        out = export(d, "captions", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                     captions={"style": "highlight", "cy": 0.5, "size": 0.14, "highlightColor": 0x00FF00,
                               "cues": [{"start": 0, "end": 2, "text": "one two",
                                         "words": [{"text": "one", "start": 0, "end": 1},
                                                   {"text": "two", "start": 1, "end": 2}]}]})
        lime = lambda r, g, b: g > 200 and r < 120 and b < 120
        early = frame_rgb(out, 0.5, 640, 360)
        late = frame_rgb(out, 1.5, 640, 360)
        left_early = count(region(early, 640, 360, 0.25, 0.5, 0.35, 0.65), lime)
        right_early = count(region(early, 640, 360, 0.5, 0.75, 0.35, 0.65), lime)
        left_late = count(region(late, 640, 360, 0.25, 0.5, 0.35, 0.65), lime)
        right_late = count(region(late, 640, 360, 0.5, 0.75, 0.35, 0.65), lime)
        check("first word highlighted first", left_early > 50 and right_early < left_early / 4, f"{left_early} {right_early}")
        check("then the second word", right_late > 50 and left_late < right_late / 4, f"{left_late} {right_late}")
        expect_colors("no caption after the cue", out, 3.0, 640, 360, [((0.3, 0.5), "green"), ((0.7, 0.5), "magenta")])
        out = export(d, "captions_box", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                     captions={"style": "classic", "cy": 0.5, "size": 0.12,
                               "cues": [{"start": 0, "end": 6, "text": "Hello there"}]})
        # Over red|blue the box darkens the colour (pure red/blue reach 255) and the text is white.
        band = region(frame_rgb(out, 0.5, 640, 360), 640, 360, 0.3, 0.7, 0.43, 0.57)
        dark = count(band, lambda r, g, b: max(r, g, b) < 190)
        bright = count(band, lambda r, g, b: min(r, g, b) > 200)
        check("classic captions: a dark box with white text", dark > len(band) * 0.4 and bright > 30, f"{dark} {bright} of {len(band)}")

        print("colour adjustments")
        out = export(d, "grey", sourcePath=src, cameraPath=cam, width=640, height=360,
                     panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                     sourceAdjust={"brightness": 0, "contrast": 1, "saturation": 0, "warmth": 0})
        r, g, b = pixel(frame_rgb(out, 0.5, 640, 360), 640, 360, 0.2, 0.5)
        check("saturation 0 turns red grey", max(r, g, b) - min(r, g, b) < 20, f"{(r, g, b)}")
        warm = export(d, "warm", sourcePath=src, cameraPath=cam, width=640, height=360,
                      panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                      sourceAdjust={"brightness": 0, "contrast": 1, "saturation": 1, "warmth": 1})
        cool = export(d, "cool", sourcePath=src, cameraPath=cam, width=640, height=360,
                      panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                      sourceAdjust={"brightness": 0, "contrast": 1, "saturation": 1, "warmth": -1})
        wr, _, wb = pixel(frame_rgb(warm, 4.5, 640, 360), 640, 360, 0.2, 0.5)  # cyan
        cr, _, cb = pixel(frame_rgb(cool, 4.5, 640, 360), 640, 360, 0.2, 0.5)
        check("warmth adds red and takes away blue", wr - wb > cr - cb + 20, f"warm {(wr, wb)} cool {(cr, cb)}")

        print("cut-out: no person in the camera, so the background shows through")
        out = export(d, "cutout", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 0.5), pane("camera", 0, 0.5, 1, 0.5)], segments=whole,
                     background={"red": 1, "green": 0, "blue": 1, "blur": False}, cameraCutout=True)
        expect_colors("cut-out camera shows the background", out, 1.0, 360, 640,
                      [((0.2, 0.25), "red"), ((0.5, 0.75), "magenta"), ((0.25, 0.6), "magenta")])

        print("ducking: the video is lower while you talk (2-4 s)")
        out = export(d, "duck", sourcePath=src, cameraPath=cam, width=360, height=640, micVolume=0.0,
                     panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                     duck={"intervals": [[2, 4]], "level": 0.25})
        loud = mean_volume(out, 0.5, 1.5)
        ducked = mean_volume(out, 2.4, 3.7)
        after = mean_volume(out, 4.6, 5.6)
        check("about 12 dB lower while ducked", 9 < loud - ducked < 15, f"{loud} -> {ducked}")
        check("back up afterwards", abs(after - loud) < 2, f"{loud} vs {after}")

        print("whistle detection, rendering and overlapping levels")
        tone = os.path.join(d, "whistle.m4a")
        enhanced = os.path.join(d, "enhanced.caf")
        ffmpeg("-f", "lavfi", "-i", "sine=frequency=1300:duration=4", "-af",
               "volume='if(between(t,1,3),1,0)':eval=frame", "-c:a", "aac", tone)
        label, a, b, hz = run([BIN, "whistle", tone, enhanced]).stdout.split()
        check("pitch and boundaries", label == "WHISTLE" and abs(float(hz)-1300)<8 and
              abs(float(a)-1)<0.1 and abs(float(b)-3)<0.1)
        check("whistle is clearer", mean_volume(enhanced, 1.4, 2.6) > mean_volume(tone, 1.4, 2.6)+2)
        ffmpeg("-f", "lavfi", "-i", "sine=frequency=240:duration=2", "-c:a", "aac", tone)
        check("low tone ignored", not run([BIN, "whistle", tone, enhanced]).stdout.strip())
        out = export(d, "whistleduck", sourcePath=src, cameraPath=cam, width=360, height=640, micVolume=0.0,
                     panes=[pane("source", 0, 0, 1, 1)], segments=whole,
                     duck={"intervals": [[1, 3]], "level": 0.5},
                     whistleDuck={"intervals": [[2, 4]], "level": 0.0})
        check("whistle solo wins overlap", mean_volume(out, 2.4, 3.7) < -60)
        check("independent speech level", 4 < mean_volume(out, 4.6, 5.6)-mean_volume(out, 1.2, 1.7) < 8)

        print("effects: a flash, black and white, and a zoom punch, on the take clock")
        full = [pane("source", 0, 0, 1, 1)]
        out = export(d, "effects", sourcePath=src, cameraPath=cam, width=360, height=640, panes=full, segments=whole,
                     effects=[{"kind": "flash", "start": 0.5, "end": 1.5, "intensity": 1.0},
                              {"kind": "mono", "start": 2.5, "end": 3.5, "intensity": 1.0},
                              {"kind": "zoomPunch", "start": 4.0, "end": 5.0, "intensity": 1.0}])
        flash = frame_rgb(out, 0.55, 360, 640)
        r, g, b = pixel(flash, 360, 640, 0.25, 0.5)
        check("the flash whitens the frame", min(r, g, b) > 200, str((r, g, b)))
        after = nearest(pixel(frame_rgb(out, 1.8, 360, 640), 360, 640, 0.25, 0.5))
        check("and is gone after it ends", after == "red", after)
        r, g, b = pixel(frame_rgb(out, 3.0, 360, 640), 360, 640, 0.25, 0.5)
        check("black and white has no colour", max(r, g, b) - min(r, g, b) < 25, str((r, g, b)))
        # A letterboxed picture over magenta: zooming in makes the picture band taller, so a point
        # just above it turns from background to picture.
        out = export(d, "zoom_punch", sourcePath=src, cameraPath=cam, width=360, height=640,
                     panes=[pane("source", 0, 0, 1, 1, fill=False)], segments=whole,
                     background={"red": 1, "green": 0, "blue": 1, "blur": False},
                     effects=[{"kind": "zoomPunch", "start": 4.0, "end": 5.0, "intensity": 1.0}])
        before = nearest(pixel(frame_rgb(out, 5.5, 360, 640), 360, 640, 0.25, 0.33))
        during = nearest(pixel(frame_rgb(out, 4.15, 360, 640), 360, 640, 0.25, 0.33))
        check("the zoom punch magnifies the frame", (before, during) == ("magenta", "cyan"), f"{before} -> {during}")

        print("retouch: smoother skin evens out a skin-coloured, speckled picture")
        speckle = os.path.join(d, "speckle.mp4")
        ffmpeg("-f", "lavfi", "-i", "color=c=0xC8906E:s=360x640:d=3:r=30",
               "-f", "lavfi", "-i", "sine=frequency=500:duration=3",
               "-vf", "noise=alls=60:allf=t", "-c:v", "libx264", "-pix_fmt", "yuv420p",
               "-c:a", "aac", "-shortest", speckle)
        cam_only = [pane("camera", 0, 0, 1, 1)]
        seg3 = [{"camStart": 0, "camEnd": 3, "sourceStart": 0, "freeze": False}]
        rough = export(d, "skin_plain", sourcePath=src, cameraPath=speckle, width=360, height=640, panes=cam_only, segments=seg3)
        soft = export(d, "skin_smooth", sourcePath=src, cameraPath=speckle, width=360, height=640, panes=cam_only, segments=seg3,
                      cameraAdjust={"brightness": 0, "contrast": 1, "saturation": 1, "warmth": 0, "smooth": 1.0})

        def spread(path):
            px = region(frame_rgb(path, 1.0, 360, 640), 360, 640, 0.3, 0.7, 0.3, 0.7)
            reds = [p[0] for p in px]
            mean = sum(reds) / len(reds)
            return (sum((r - mean) ** 2 for r in reds) / len(reds)) ** 0.5

        check("skin is much smoother", spread(soft) < spread(rough) * 0.5, f"{spread(rough):.1f} -> {spread(soft):.1f}")

        print("auto enhance: a dark frame gets lifted")
        dark = os.path.join(d, "dark.mp4")
        ffmpeg("-i", src, "-vf", "eq=brightness=-0.35", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-an", dark)
        res = subprocess.run([BIN, "suggest", dark, "1.0"], capture_output=True, text=True)
        check("suggests settings", res.returncode == 0 and "SUGGEST" in res.stdout, res.stdout + res.stderr)
        if "SUGGEST" in res.stdout:
            vals = dict(kv.split("=") for kv in res.stdout.split()[1:])
            check("brightens or lifts the shadows", float(vals["brightness"]) > 0 or float(vals["shadows"]) > 0, res.stdout)

        print("cover: one frame of the finished video, drawn like the export, with a title")
        job = {"sourcePath": src, "cameraPath": cam, "width": 360, "height": 640, "fps": 30, "sourceVolume": 1.0,
               "micVolume": 1.0, "panes": [pane("source", 0, 0, 1, 1)], "segments": whole,
               "clips": [{"camStart": 0, "camEnd": 2}, {"camStart": 4, "camEnd": 6}],
               "overlays": [{"id": "t", "kind": "text", "start": 4.0, "end": 5.0, "cx": 0.5, "cy": 0.2, "size": 0.08,
                             "text": "COVER", "textStyle": "box", "color": 0x0000FF}],
               "outputPath": os.path.join(d, "cover.jpg")}
        jp = os.path.join(d, "cover.json")
        with open(jp, "w") as f:
            json.dump(job, f)
        res = subprocess.run([BIN, jp], capture_output=True, text=True, env={**os.environ, "FRAME_AT": "2.5"})
        check("renders a frame", res.returncode == 0 and os.path.exists(job["outputPath"]), res.stdout + res.stderr)
        if res.returncode == 0:
            cover = frame_rgb(job["outputPath"], None, 360, 640)
            # 2.5 s of the finished video is 4.5 s of the take: cyan on the left, after the cut.
            check("from the right moment of the take", nearest(pixel(cover, 360, 640, 0.25, 0.6)) == "cyan",
                  nearest(pixel(cover, 360, 640, 0.25, 0.6)))
            box = region(cover, 360, 640, 0.3, 0.7, 0.17, 0.23)
            check("with the title on it", count(box, lambda r, g, b: b > 150 and r < 90 and g < 90) > 50)

        print("transitions: a dip to black at the cut between kept clips")
        out = export(d, "transition", sourcePath=src, cameraPath=cam, width=360, height=640, panes=full, segments=whole,
                     clips=[{"camStart": 0, "camEnd": 2}, {"camStart": 4, "camEnd": 6}],
                     transition="fadeBlack", transitionDuration=0.6)
        r, g, b = pixel(frame_rgb(out, 2.0, 360, 640), 360, 640, 0.25, 0.5)
        check("black at the cut", max(r, g, b) < 40, str((r, g, b)))
        check("normal away from it", nearest(pixel(frame_rgb(out, 1.0, 360, 640), 360, 640, 0.25, 0.5)) == "red")
        check("and after it", nearest(pixel(frame_rgb(out, 3.0, 360, 640), 360, 640, 0.25, 0.5)) == "cyan")

        print("added sounds: a tone laid on the output timeline at 2-4 s")
        tone = os.path.join(d, "tone.m4a")
        ffmpeg("-f", "lavfi", "-i", "sine=frequency=1000:duration=10", "-c:a", "aac", tone)
        quiet = {"sourcePath": src, "cameraPath": cam, "width": 360, "height": 640, "sourceVolume": 0.0,
                 "micVolume": 0.0, "panes": [pane("source", 0, 0, 1, 1)], "segments": whole}
        out = export(d, "sound_clip", **quiet,
                     audioClips=[{"path": tone, "at": 2, "from": 3, "duration": 2}])
        check("silent before the sound", mean_volume(out, 0.3, 1.7) < -60, str(mean_volume(out, 0.3, 1.7)))
        check("heard while it plays", mean_volume(out, 2.3, 3.7) > -30, str(mean_volume(out, 2.3, 3.7)))
        check("silent after it", mean_volume(out, 4.3, 5.7) < -60, str(mean_volume(out, 4.3, 5.7)))

        print("added sounds: overlapping sounds each get a track, and both are heard")
        out = export(d, "sound_overlap", **quiet,
                     audioClips=[{"path": tone, "at": 1, "duration": 3, "volume": 0.5},
                                 {"path": tone, "at": 2, "duration": 3, "volume": 0.5}])
        one = mean_volume(out, 1.2, 1.8)
        both = mean_volume(out, 2.2, 3.8)
        check("louder where they overlap", both - one > 3, f"{one} -> {both}")

        print("added sounds: fade in, and music lowered while you talk (2-4 s)")
        out = export(d, "sound_duck", **quiet,
                     audioClips=[{"path": tone, "at": 0, "duration": 6, "fadeIn": 1.0, "duck": True}],
                     musicDuck={"intervals": [[2, 4]], "level": 0.25})
        start = mean_volume(out, 0.0, 0.25)
        loud = mean_volume(out, 1.2, 1.7)
        ducked = mean_volume(out, 2.4, 3.7)
        after = mean_volume(out, 4.6, 5.6)
        check("starts quiet and fades in", loud - start > 10, f"{start} -> {loud}")
        check("about 12 dB lower while you talk", 9 < loud - ducked < 15, f"{loud} -> {ducked}")
        check("back up afterwards", abs(after - loud) < 2, f"{loud} vs {after}")

        print("cleaned-up voice: another file's sound replaces the camera's")
        hush = os.path.join(d, "hush.m4a")
        ffmpeg("-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono", "-t", "6", "-c:a", "aac", hush)
        out = export(d, "mic_replaced", sourcePath=src, cameraPath=cam, width=360, height=640, sourceVolume=0.0,
                     panes=[pane("camera", 0, 0, 1, 1)], segments=whole, micAudioPath=hush)
        check("the camera's tone is gone", mean_volume(out, 0.5, 5.5) < -60, str(mean_volume(out, 0.5, 5.5)))

        print("review mix: separated vocals follow freezes, backing muted")
        parts = dict(sourcePath=src, cameraPath=cam, width=360, height=640, micVolume=0, panes=full,
                     sourceAudioPaths=[tone, hush], sourceAudioGains=[1.0, 0.0],
                     segments=[{"camStart": 0, "camEnd": 1, "sourceStart": 0, "freeze": False},
                               {"camStart": 1, "camEnd": 3, "sourceStart": 1, "freeze": True},
                               {"camStart": 3, "camEnd": 6, "sourceStart": 1, "freeze": False}])
        out = export(d, "separated", **parts)
        check("vocal after freeze", mean_volume(out, 3.5, 5.5) > -30)
        check("vocal silent during freeze", mean_volume(out, 1.3, 2.7) < -50)
        mix = os.path.join(d, "review.m4a")
        jp = os.path.join(d, "separated.json")
        run([BIN, jp], env=dict(os.environ, AUDIO_OUT=mix))
        check("review renders current mix", mean_volume(mix, 3.5, 5.5) > -30 and mean_volume(mix, 1.3, 2.7) < -50)
        report = run([BIN, "review", mix, mix]).stdout
        check("correlation of identical signals", "Optional(1.0)" in report, report)
        parts["sourceAudioGains"] = [0.0, 1.0]
        out = export(d, "backing", **parts)
        check("no original audio or vocals with silent backing", mean_volume(out, 3.5, 5.5) < -60)
        check("no spurious correlation against silence", "correlation=nil" in run([BIN, "review", mix, hush]).stdout)

        print("listening to a take: quiet, then loud, then quiet")
        loudtake = os.path.join(d, "loudtake.mp4")
        ffmpeg("-f", "lavfi", "-i", "color=c=black:s=160x284:d=6:r=30",
               "-f", "lavfi", "-i", "sine=frequency=600:duration=6",
               "-af", "volume='if(between(t,2,4),1,0.02)':eval=frame",
               "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", loudtake)
        res = subprocess.run([BIN, "analyze", loudtake], capture_output=True, text=True)
        check("analysis runs", res.returncode == 0 and "ANALYZED" in res.stdout, res.stdout + res.stderr)
        if "ANALYZED" in res.stdout:
            values = [float(v) for v in res.stdout.split("loudness=")[1].split()[0].split(",")]
            step = float(res.stdout.split("step=")[1].split()[0])
            mid = values[int(3.0 / step)]
            edge = values[int(0.5 / step)]
            check("about 6 s of values", abs(len(values) * step - 6) < 0.6, str(len(values)))
            check("loud in the middle, quiet before", mid > edge * 10, f"{edge:.4f} vs {mid:.4f}")

        print("taking the sound out of a video")
        res = subprocess.run([BIN, "extract", src, os.path.join(d, "extracted.m4a")], capture_output=True, text=True)
        length = float(res.stdout.split()[-1]) if res.returncode == 0 else 0
        check("the whole 6 s comes out", abs(length - 6) < 0.1, res.stdout + res.stderr)

        print("speaking text with a system voice")
        res = subprocess.run([BIN, "speak", "Welcome back to the channel.", os.path.join(d, "spoken.caf")],
                             capture_output=True, text=True)
        spoken = float(res.stdout.split()[1]) if res.returncode == 0 else 0
        check("speech is written", spoken > 0.8, res.stdout + res.stderr)
        if spoken > 0.8:
            check("and it's audible", mean_volume(os.path.join(d, "spoken.caf"), 0, spoken) > -40,
                  str(mean_volume(os.path.join(d, "spoken.caf"), 0, spoken)))

        print("on-device transcription of a take's sound (macOS 26+, uses `say`)")
        major = int(run(["sw_vers", "-productVersion"]).stdout.split(".")[0])
        if major < 26 or subprocess.run(["which", "say"], capture_output=True).returncode != 0:
            print("  SKIP needs macOS 26 or later and the say command")
        else:
            speech = os.path.join(d, "speech.aiff")
            run(["say", "-o", speech, "Hello everyone. Today we are reacting to a brand new video."])
            take = os.path.join(d, "take_with_speech.mp4")
            ffmpeg("-i", cam, "-i", speech, "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "aac", "-shortest", take)
            res = subprocess.run([BIN, "transcribe", take], capture_output=True, text=True)
            words = [l.split(" ", 3) for l in res.stdout.splitlines() if l.startswith("WORD ")]
            check("transcription succeeds", res.returncode == 0, res.stdout + res.stderr)
            text = " ".join(w[3] for w in words).lower()
            check("the words are heard", "reacting" in text and "video" in text, text)
            starts = [float(w[1]) for w in words]
            check("words come with times, in order", len(starts) > 5 and starts == sorted(starts)
                  and all(float(w[2]) >= float(w[1]) for w in words), str(words[:4]))

        print("importImage: rotated iPhone JPEG comes out upright and capped")
        jpg = os.path.join(d, "landscape.jpg")
        ffmpeg("-i", png, "-q:v", "2", jpg)
        raw = open(jpg, "rb").read()
        # EXIF APP1 with Orientation = 6 (rotate 90 degrees clockwise to display), like iPhone photos.
        tiff = b"MM\x00\x2a\x00\x00\x00\x08" + b"\x00\x01" + b"\x01\x12\x00\x03\x00\x00\x00\x01\x00\x06\x00\x00" + b"\x00\x00\x00\x00"
        app1 = b"Exif\x00\x00" + tiff
        rotated = os.path.join(d, "rotated.jpg")
        open(rotated, "wb").write(raw[:2] + b"\xff\xe1" + (len(app1) + 2).to_bytes(2, "big") + app1 + raw[2:])
        imported = os.path.join(d, "imported.jpg")
        res = subprocess.run([BIN, "import", rotated, imported, "320"], capture_output=True, text=True)
        check("importImage succeeds", res.returncode == 0, res.stdout + res.stderr)
        check("importImage applies the rotation and caps the longer side", "IMPORTED 180x320" in res.stdout, res.stdout)
        data = frame_rgb(imported, None, 180, 320)
        check("imported photo is upright: left half is now on top", nearest(pixel(data, 180, 320, 0.5, 0.2)) == "red")
        check("imported photo bottom is blue", nearest(pixel(data, 180, 320, 0.5, 0.8)) == "blue")

    print()
    if FAILS:
        print(f"{len(FAILS)} check(s) failed: {FAILS}")
        sys.exit(1)
    print("all composer checks passed")


if __name__ == "__main__":
    main()
