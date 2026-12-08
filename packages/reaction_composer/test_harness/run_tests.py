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
    build = subprocess.run(["swiftc", "-O", CORE, os.path.join(HERE, "main.swift"), "-o", BIN],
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
