"""Format choice rules of the on-device engine (no network)."""

import json
import os
import sys

import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "app"))

import rs_engine as e  # noqa: E402


def fmt(fid, vcodec="none", acodec="none", w=None, h=None, tbr=100, protocol="https", ext="mp4", size=None):
    return {"format_id": fid, "vcodec": vcodec, "acodec": acodec, "width": w, "height": h,
            "tbr": tbr, "protocol": protocol, "ext": ext, "filesize": size}


YOUTUBE = [
    fmt("140", acodec="mp4a.40.2", tbr=130, ext="m4a"),
    fmt("251", acodec="opus", tbr=160, ext="webm"),
    fmt("134", vcodec="avc1.4D401E", w=640, h=360, tbr=300),
    fmt("136", vcodec="avc1.64001F", w=1280, h=720, tbr=1500),
    fmt("137", vcodec="avc1.640028", w=1920, h=1080, tbr=3000),
    fmt("248", vcodec="vp9", w=1920, h=1080, tbr=2500, ext="webm"),
    fmt("399", vcodec="av01.0.08M.08", w=1920, h=1080, tbr=2000),
    fmt("96", vcodec="avc1.640028", acodec="mp4a.40.2", w=1920, h=1080, protocol="m3u8_native"),
]


def ids(chosen):
    return [f["format_id"] for f in chosen]


def test_youtube_picks_h264_video_and_aac_audio_under_the_cap():
    assert ids(e.pick_formats(YOUTUBE, 720)) == ["136", "140"]
    assert ids(e.pick_formats(YOUTUBE, 1080)) == ["137", "140"]


def test_hls_vp9_and_av1_are_never_picked():
    for chosen in (e.pick_formats(YOUTUBE, 1080), e.pick_formats(YOUTUBE, 360)):
        for f in chosen:
            assert f["format_id"] not in ("96", "248", "399", "251")


def test_cap_uses_the_short_side_for_vertical_video():
    vertical = [fmt("v1080", vcodec="avc1", w=1080, h=1920, tbr=3000),
                fmt("v720", vcodec="avc1", w=720, h=1280, tbr=1500),
                fmt("a", acodec="mp4a", tbr=128)]
    assert ids(e.pick_formats(vertical, 1080)) == ["v1080", "a"]
    assert ids(e.pick_formats(vertical, 720)) == ["v720", "a"]


def test_combined_file_is_used_when_it_is_as_good():
    formats = [fmt("sd", vcodec="h264", acodec="aac", w=540, h=960, tbr=800),
               fmt("hd-v", vcodec="avc1", w=540, h=960, tbr=900),
               fmt("a", acodec="mp4a", tbr=128)]
    assert ids(e.pick_formats(formats, 1080)) == ["sd"]


def test_separate_streams_win_when_the_picture_is_better():
    formats = [fmt("sd", vcodec="h264", acodec="aac", w=360, h=640, tbr=500),
               fmt("hd-v", vcodec="avc1", w=720, h=1280, tbr=1500),
               fmt("a", acodec="mp4a", tbr=128)]
    assert ids(e.pick_formats(formats, 1080)) == ["hd-v", "a"]


def test_silent_post_downloads_video_only():
    reel = [fmt("dash-v", vcodec="avc1.64001F", w=720, h=1280, tbr=1000),
            fmt("0", vcodec=None, acodec="none")]
    assert ids(e.pick_formats(reel, 1080)) == ["dash-v"]


def test_unusable_audio_is_refused_instead_of_a_silent_video():
    formats = [fmt("v", vcodec="avc1", w=1280, h=720), fmt("a", acodec="opus", ext="webm")]
    with pytest.raises(e.EngineError):
        e.pick_formats(formats, 1080)


def test_vp9_only_is_refused():
    with pytest.raises(e.EngineError):
        e.pick_formats([fmt("v", vcodec="vp9", w=1280, h=720, ext="webm"),
                        fmt("a", acodec="mp4a")], 1080)


def test_qualities_list_only_downloadable_heights():
    q = e.build_qualities(YOUTUBE)
    assert q[0] == {"id": "best", "label": "Best (1080p)", "height": 1080}
    assert [x["id"] for x in q[1:]] == ["720", "360"]


def test_format_spec_adds_a_fallback_per_stream():
    spec = e.format_spec(e.pick_formats(YOUTUBE, 1080), YOUTUBE)
    assert spec == "137/136,140"


def test_platform_names_match_the_server():
    assert e.platform_name("YoutubeTab") == "YouTube"
    assert e.platform_name("TikTok") == "TikTok"
    assert e.platform_name("Twitter") == "X"
    assert e.platform_name("Vimeo") == "Vimeo"


def test_bad_url_returns_a_json_error():
    out = json.loads(e.resolve(json.dumps({"url": "not a link"})))
    assert out == {"error": "Paste a full http(s) link to a video"}


def test_progress_and_cancel_for_unknown_jobs():
    assert json.loads(e.progress("nope"))["status"] == "unknown"
    assert json.loads(e.cancel("nope")) == {"ok": True}


# --- fragmented MP4 duration fix ---------------------------------------------------------

import struct  # noqa: E402


def box(kind, payload):
    return struct.pack(">I4s", 8 + len(payload), kind) + payload


def full_box_v0(kind, duration_offset, duration, total=100):
    body = bytearray(total)
    struct.pack_into(">I", body, duration_offset, duration)
    return box(kind, bytes(body))


def mp4(fragmented):
    mvhd = full_box_v0(b"mvhd", 16, 290816)
    tkhd = full_box_v0(b"tkhd", 20, 290816)
    mdhd = full_box_v0(b"mdhd", 16, 290816)
    moov = box(b"moov", mvhd + box(b"trak", tkhd + box(b"mdia", mdhd)))
    tail = box(b"moof", b"\x00" * 16) + box(b"mdat", b"\x01" * 32) if fragmented else box(b"mdat", b"\x01" * 32)
    return box(b"ftyp", b"isom\x00\x00\x02\x00") + moov + tail


def durations(data):
    found = {}
    e._walk(bytearray(data), 0, len(data), found)
    return {k.decode(): struct.unpack(">I", data[found[k][0] + off:found[k][0] + off + 4])[0]
            for k, off in ((b"mvhd", 16), (b"tkhd", 20), (b"mdhd", 16))}


def test_fragmented_mp4_with_a_header_length_gets_zero_durations(tmp_path):
    path = tmp_path / "f133.mp4"
    original = mp4(fragmented=True)
    path.write_bytes(original)
    assert e.fix_fragmented_mp4(str(path)) is True
    fixed = path.read_bytes()
    assert len(fixed) == len(original)
    assert durations(fixed) == {"mvhd": 0, "tkhd": 0, "mdhd": 0}
    changed = [i for i, (a, b) in enumerate(zip(original, fixed)) if a != b]
    assert len(changed) <= 12  # only the three 4-byte duration fields
    assert e.fix_fragmented_mp4(str(path)) is False  # idempotent


def test_regular_mp4_is_left_alone(tmp_path):
    path = tmp_path / "normal.mp4"
    path.write_bytes(mp4(fragmented=False))
    assert e.fix_fragmented_mp4(str(path)) is False
    assert durations(path.read_bytes()) == {"mvhd": 290816, "tkhd": 290816, "mdhd": 290816}


def test_non_mp4_files_are_ignored(tmp_path):
    path = tmp_path / "audio.webm"
    path.write_bytes(b"\x1aE\xdf\xa3" + b"\x00" * 64)
    assert e.fix_fragmented_mp4(str(path)) is False
